import XCTest

/// 0.7.0: the tab order, Settings' blocked addresses, identities and AI approvals, Ask in the search, invitations,
/// guests and reminders, calendar edits, contact photos and the trash for good, the phone's own contacts, and a
/// message's footer links. test40-42 run with no suite (CI): a made-up suite answers (`-HearthDemoSuite`). test45 runs
/// against the live suite as the signed-in account (test01 first).
extension HearthUITests {
    func demoSuite() -> XCUIApplication {
        let app = launch(reset: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSuite", "-HearthDemoPhoneContacts"])
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))
        return app
    }

    func goBack(_ app: XCUIApplication) {
        let b = app.navigationBars.buttons.element(boundBy: 0)
        if b.waitForExistence(timeout: 5) { b.tap() }
        sleep(1)
    }

    /// Case aside: iOS 18 shows (and reports) a plain list's section header in capitals ("1,604 IDENTITIES"), iOS 26 as
    /// written.
    func waitLabel(_ e: XCUIElement, contains s: String, timeout: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if e.exists && e.label.localizedCaseInsensitiveContains(s) { return true }; usleep(300_000) }
        return false
    }

    /// A confirmation dialog's button: by its identifier, else by its label in a sheet or an alert (an older iOS).
    func confirm(_ app: XCUIApplication, _ id: String, _ label: String) {
        let byId = app.buttons[id].firstMatch
        // the alert's buttons take a tap only once it has finished coming in
        if byId.waitForExistence(timeout: 5) { sleep(1); byId.tap(); return }
        for b in [app.sheets.buttons[label].firstMatch, app.alerts.buttons[label].firstMatch] where b.exists { b.tap(); return }
        shot("fail-confirm-\(id)")
        XCTFail("no \(id)\n\(describe(app))")
    }

    /// Any text on screen holding `s` (an error line's words: its own identifier is not kept on every iOS).
    func textShown(_ app: XCUIApplication, _ s: String, timeout: TimeInterval = 10) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch.waitForExistence(timeout: timeout)
    }

    func allowNotifications() {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = sb.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
    }

    func openSettings(_ app: XCUIApplication, _ id: String) {
        tab(app, "Settings")
        let link = element(app, id)
        _ = link.waitForExistence(timeout: 5)
        for _ in 0..<3 where !(link.exists && link.isHittable) { app.swipeUp() }
        for _ in 0..<6 where !(link.exists && link.isHittable) { app.swipeDown() }
        if !link.exists { shot("fail-settings-\(id)") }
        XCTAssertTrue(link.waitForExistence(timeout: 10), describe(app))
        link.tap()
    }

    // MARK: offline

    func test40_tabsAndSettingsOffline() throws {
        let app = demoSuite()
        // the standard order on an iPhone: Search, Mail, Chat, Calendar in the bar; Mail open
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "Search")
            XCTAssertTrue(app.tabBars.buttons["Mail"].isSelected)
        }
        shot("100-tabs-standard")
        openSettings(app, "settingsTabOrder")
        XCTAssertTrue(element(app, "tabDown-search").waitForExistence(timeout: 10), describe(app))
        element(app, "tabDown-search").tap()
        sleep(1)
        shot("101-tab-order")
        goBack(app)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "Mail", describe(app))
            XCTAssertEqual(app.tabBars.buttons.element(boundBy: 1).label, "Search", describe(app))
        }
        openSettings(app, "settingsTabOrder")
        var reset = element(app, "tabOrderReset")
        for _ in 0..<3 where !(reset.exists && reset.isHittable) { app.swipeUp() }
        if !reset.exists { reset = app.buttons["Back to the standard order"].firstMatch }
        if !reset.exists { shot("fail-tab-reset") }
        reset.tap()
        sleep(1)
        shot("101b-after-reset")
        // the bar takes the standard order on the way back
        if element(app, "tabOrderReset").exists { goBack(app) }
        if UIDevice.current.userInterfaceIdiom == .phone { XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "Search") }

        // blocked addresses
        openSettings(app, "settingsBlocked")
        XCTAssertTrue(element(app, "blocked-old-deals@annabelle.longname.example.net").waitForExistence(timeout: 10), describe(app))
        let f = app.textFields["blockField"]
        f.tap(); f.typeText("new-1@annabelle.longname.example.net")
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        app.buttons["blockButton"].tap()
        XCTAssertTrue(element(app, "blocked-new-1@annabelle.longname.example.net").waitForExistence(timeout: 10), describe(app))
        shot("102-blocked")
        element(app, "unblock-new-1@annabelle.longname.example.net").tap()
        confirm(app, "confirmUnblock", "Unblock")
        XCTAssertTrue(waitGone(element(app, "blocked-new-1@annabelle.longname.example.net")), describe(app))
        f.tap(); f.typeText("annabelle.longname@example.net")
        // a fresh simulator's keyboard shows its "slide to type" tip once, over the form
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        app.buttons["blockButton"].tap()
        XCTAssertTrue(textShown(app, "cannot be blocked"), describe(app))
        goBack(app)

        // identities: 1,604, a hundred at a time, searched by the suite
        openSettings(app, "settingsIdentities")
        XCTAssertTrue(waitLabel(element(app, "identitiesTotal"), contains: "1,604 identities"), describe(app))
        for _ in 0..<30 where !element(app, "identity-alias0130@example.net").exists { app.swipeUp(velocity: .fast) }
        if !element(app, "identity-alias0130@example.net").exists { shot("fail-identities-paging") }
        XCTAssertTrue(element(app, "identity-alias0130@example.net").exists, "the second page did not come\n\(describe(app))")
        let search = app.searchFields.firstMatch
        for _ in 0..<20 where !search.exists { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap(); search.typeText("alias1500")
        let a1500 = element(app, "identity-alias1500@example.net")
        XCTAssertTrue(a1500.waitForExistence(timeout: 10), describe(app))
        shot("103-identities-search")
        a1500.tap()
        let name = app.textFields["identityName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        let rt = app.textFields["identityReplyTo"]; rt.tap(); rt.typeText("help@example.net")
        app.buttons["saveIdentity"].tap()
        XCTAssertTrue(waitGone(name), describe(app))
        clearSearch(app)
        let def = element(app, "identity-annabelle.longname@example.net")
        XCTAssertTrue(def.waitForExistence(timeout: 10), describe(app))
        def.tap()
        let del = app.buttons["deleteIdentity"]
        for _ in 0..<3 where !(del.exists && del.isHittable) { app.swipeUp() }
        del.tap()
        confirm(app, "confirmDeleteIdentity", "Delete")
        XCTAssertTrue(textShown(app, "default identity cannot be removed"), describe(app))
        shot("104-identity-default-refused")
        app.buttons["cancelIdentity"].tap()
        sleep(1)
        app.buttons["addIdentityButton"].tap()
        let em = app.textFields["identityEmail"]; XCTAssertTrue(em.waitForExistence(timeout: 10))
        em.tap(); em.typeText("x@else.org")
        app.buttons["saveIdentity"].tap()
        XCTAssertTrue(textShown(app, "is not one of your addresses"), describe(app))
        app.buttons["cancelIdentity"].tap()
        sleep(1)
        goBack(app)

        // AI approvals
        openSettings(app, "settingsAI")
        XCTAssertTrue(waitLabel(element(app, "aiStatus-search"), contains: "Not agreed"), describe(app))
        XCTAssertTrue(waitLabel(element(app, "aiStatus-calendar-auto"), contains: "Not set up"), describe(app))
        shot("105-ai-approvals")
        element(app, "aiAgree-search").tap()
        XCTAssertTrue(element(app, "aiNotice").waitForExistence(timeout: 10))
        app.buttons["aiAgreeConfirm"].tap()
        XCTAssertTrue(waitLabel(element(app, "aiStatus-search"), contains: "Agreed"), describe(app))
        element(app, "aiWithdraw-search").tap()
        confirm(app, "confirmWithdraw", "Withdraw")
        XCTAssertTrue(waitLabel(element(app, "aiStatus-search"), contains: "Not agreed"), describe(app))
    }

    func test41_searchAndCalendarOffline() throws {
        let app = demoSuite()
        tab(app, "Mail")
        // Calendar: an invitation, no calendar yet on the suite, one made, then yes
        tab(app, "Calendar")
        let banner = element(app, "invitationsBanner")
        XCTAssertTrue(banner.waitForExistence(timeout: 15), describe(app))
        banner.tap()
        let yes = app.buttons["answer-accepted-7"]
        XCTAssertTrue(yes.waitForExistence(timeout: 10), describe(app))
        shot("111-invitations")
        yes.tap()
        let make = app.alerts.buttons["Make a calendar"]
        XCTAssertTrue(make.waitForExistence(timeout: 10), describe(app))
        make.tap()
        XCTAssertTrue(waitLabel(element(app, "invitationState-7"), contains: "You said yes"), describe(app))
        app.buttons["Done"].firstMatch.tap()
        sleep(1)

        // a new event with a guest (any address) and a reminder
        app.buttons["newEventButton"].tap()
        let title = app.textFields["eventTitleField"]
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.tap(); title.typeText("Guest test")
        let guest = app.textFields["guestField"]
        for _ in 0..<3 where !(guest.exists && guest.isHittable) { app.swipeUp() }
        guest.tap(); guest.typeText("friend@gmail.com\n")
        XCTAssertTrue(element(app, "guest-friend@gmail.com").waitForExistence(timeout: 5), describe(app))
        let menu = app.buttons["addReminderMenu"]
        for _ in 0..<3 where !(menu.exists && menu.isHittable) { app.swipeUp() }
        let fifteen = app.buttons["15 minutes before"].firstMatch
        for _ in 0..<3 where !fifteen.exists { if menu.isHittable { menu.tap() } else { app.swipeUp() }; _ = fifteen.waitForExistence(timeout: 3) }
        if !fifteen.exists { shot("fail-reminder-menu") }
        fifteen.tap()
        allowNotifications()
        XCTAssertTrue(element(app, "reminder-15-display").waitForExistence(timeout: 5), describe(app))
        shot("112-event-guests-reminders")
        app.buttons["saveEventButton"].tap()
        XCTAssertTrue(waitLabel(element(app, "calendarNotice"), contains: "Invitation mailed to 1 guest"), describe(app))

        // edit calendars: delete one, asked first
        app.buttons["calendarsMenu"].tap()
        app.buttons["editCalendarsButton"].firstMatch.tap()
        let work = app.buttons["manageCalendar-Work"]
        XCTAssertTrue(work.waitForExistence(timeout: 10), describe(app))
        work.tap()
        XCTAssertTrue(app.textFields["calendarNameField"].waitForExistence(timeout: 10))
        app.buttons["deleteCalendar"].tap()
        shot("113-calendar-delete-asked")
        confirm(app, "confirmDeleteCalendar", "Delete for good")
        XCTAssertTrue(waitGone(app.textFields["calendarNameField"]), describe(app))
        app.buttons["Done"].firstMatch.tap()
        // Ask: a pointer until agreed
        tab(app, "Search")
        XCTAssertTrue(element(app, "aiPointer").waitForExistence(timeout: 10), describe(app))
        openSettings(app, "settingsAI")
        element(app, "aiAgree-search").tap()
        XCTAssertTrue(app.buttons["aiAgreeConfirm"].waitForExistence(timeout: 10)); app.buttons["aiAgreeConfirm"].tap()
        XCTAssertTrue(waitLabel(element(app, "aiStatus-search"), contains: "Agreed"), describe(app))
        tab(app, "Search")
        let toggle = app.switches["useAIToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), describe(app))
        if (toggle.value as? String) != "1" { toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap() }
        let field = app.searchFields.firstMatch
        field.tap(); field.typeText("dentist\n")
        XCTAssertTrue(waitLabel(element(app, "aiAnswerText"), contains: "dentist appointment", timeout: 15), describe(app))
        XCTAssertTrue(element(app, "aiCited-Dentist").exists, describe(app))
        sleep(1)
        shot("110-search-ask")

    }

    func test42_contactsAndFooterOffline() throws {
        let app = demoSuite()
        // All | Unread beside the age line: the read message goes, the unread stay; kept for the folder
        let unread = app.segmentedControls["mailFilter"].buttons["Unread"]
        XCTAssertTrue(unread.waitForExistence(timeout: 15), describe(app))
        XCTAssertTrue(row(app, "Minutes of the meeting").waitForExistence(timeout: 10))
        unread.tap()
        XCTAssertTrue(waitGone(row(app, "Minutes of the meeting")), describe(app))
        XCTAssertTrue(row(app, "Quarterly numbers").exists, describe(app))
        shot("119-mail-unread-filter")
        app.segmentedControls["mailFilter"].buttons["All"].tap()
        XCTAssertTrue(row(app, "Minutes of the meeting").waitForExistence(timeout: 10), describe(app))
        // reply-from: the suite's reply_from beats the To line
        let r = row(app, "Quarterly numbers")
        XCTAssertTrue(r.waitForExistence(timeout: 30), describe(app)); r.tap()
        XCTAssertTrue(waitLabel(element(app, "messageText"), contains: "Block this address", timeout: 15), describe(app))
        app.buttons["replyButton"].tap()
        waitFrom(app, "deals@annabelle.longname.example.net")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        // the footer's block link, in the app
        let block = app.links["https://login.example.net/block/demotoken"].firstMatch
        // iOS 18 draws the links of a SwiftUI Text and opens them on a tap, but does not report them to XCUITest as link
        // elements (iOS 26 does): the footer's two links are checked from iOS 26 on (a tap on 18.6 was proven by hand)
        if #unavailable(iOS 26.0), !block.waitForExistence(timeout: 5) {
            XCTContext.runActivity(named: "iOS 18: links inside a Text are not link elements; footer links not tapped") { _ in }
        } else {
        XCTAssertTrue(block.waitForExistence(timeout: 10), describe(app))
        shot("120-message-footer")
        block.tap()
        let deals = app.buttons["footerBlock-deals@annabelle.longname.example.net"]
        XCTAssertTrue(deals.waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(element(app, "footerAddress-shop-7f3@annabelle.longname.example.net").exists, describe(app))
        deals.tap()
        XCTAssertTrue(waitGone(deals), describe(app))
        shot("121-footer-blocked")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        let cal = app.links["https://calendar.example.net/app/m/demotok"].firstMatch
        XCTAssertTrue(cal.waitForExistence(timeout: 10)); cal.tap()
        XCTAssertTrue(app.buttons["footerMakeEvent"].waitForExistence(timeout: 10), describe(app))
        shot("122-footer-calendar")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        }
        backToList(app)

        // Contacts: the photo shown, taken off
        tab(app, "Contacts")
        let ann = element(app, "contact-Ann Other")
        XCTAssertTrue(ann.waitForExistence(timeout: 15), describe(app)); ann.tap()
        XCTAssertTrue(element(app, "contactPhoto").waitForExistence(timeout: 10), describe(app))
        shot("123-contact-photo")
        app.buttons["removePhotoButton"].tap()
        confirm(app, "confirmRemovePhoto", "Remove photo")
        XCTAssertTrue(waitGone(element(app, "contactPhoto")), describe(app))
        XCTAssertTrue(waitLabel(app.buttons["setPhotoButton"].firstMatch, contains: "Add photo"), describe(app))
        back(app)

        // the trash: one for good, then empty
        app.buttons["contactsFilterMenu"].tap()
        app.buttons["contactsTrashButton"].firstMatch.tap()
        let old = app.buttons["destroy-Old Contact"]
        XCTAssertTrue(old.waitForExistence(timeout: 10), describe(app))
        old.tap(); confirm(app, "confirmDestroy", "Delete for good")
        XCTAssertTrue(waitLabel(element(app, "trashNotice"), contains: "deleted for good"), describe(app))
        app.buttons["emptyTrashButton"].tap(); confirm(app, "confirmEmptyTrash", "Empty the trash")
        XCTAssertTrue(waitLabel(element(app, "trashNotice"), contains: "1 deleted for good"), describe(app))
        shot("124-trash-emptied")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)

        // the phone's own contacts: on this phone only
        app.buttons["contactsFilterMenu"].tap()
        app.buttons["Import from this phone"].firstMatch.tap()
        let promise = element(app, "phoneImportPromise")
        XCTAssertTrue(promise.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(promise.label, "Contacts imported here stay on this phone only. They are never sent to the server. Syncing contacts to the server will need an encrypted account.")
        app.buttons["phoneImportButton"].tap()
        XCTAssertTrue(waitLabel(element(app, "phoneImportResult"), contains: "2 contacts imported"), describe(app))
        shot("125-phone-import")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        let field = app.searchFields.firstMatch
        field.tap(); field.typeText("pat")
        let pat = element(app, "phoneContact-Pat Phoneonly")
        XCTAssertTrue(pat.waitForExistence(timeout: 10), describe(app))
        pat.tap()
        XCTAssertTrue(element(app, "phoneOnlyMarker").waitForExistence(timeout: 10), describe(app))
        shot("126-phone-contact")
    }
}

// MARK: live (0.7.0), as the signed-in account; mail goes out only with HEARTH_V7_SEND=1
extension HearthUITests {
    var v7Send: Bool { env["HEARTH_V7_SEND"] == "1" }

    func test45_settingsSearchMailLive() throws {
        let app = launch()
        try requireSignedIn(app)
        let s = stamp
        // tab order
        openSettings(app, "settingsTabOrder")
        XCTAssertTrue(element(app, "tabDown-search").waitForExistence(timeout: 10), describe(app))
        element(app, "tabDown-search").tap(); sleep(1)
        shot("200-live-tab-order")
        goBack(app)
        if UIDevice.current.userInterfaceIdiom == .phone { XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "Mail", describe(app)) }
        openSettings(app, "settingsTabOrder")
        let reset = app.buttons["Back to the standard order"].firstMatch
        for _ in 0..<3 where !(reset.exists && reset.isHittable) { app.swipeUp() }
        reset.tap(); sleep(1)
        if element(app, "tabOrderReset").exists { goBack(app) }
        // blocked addresses: block a masked address, see why, unblock
        openSettings(app, "settingsBlocked")
        let masked = "ios7-blk-\(s)@app-ios.mailmasker.dev"
        let f = app.textFields["blockField"]; XCTAssertTrue(f.waitForExistence(timeout: 15))
        f.tap(); f.typeText(masked)
        app.buttons["blockButton"].tap()
        let blockedRow = element(app, "blocked-\(masked)")
        if !blockedRow.waitForExistence(timeout: 20) { shot("fail-live-block"); print("V7-FAIL notice=\(element(app, "blockNotice").exists ? element(app, "blockNotice").label : "-") error=\(element(app, "blockError").exists ? element(app, "blockError").label : "-")") }
        XCTAssertTrue(blockedRow.exists, describe(app))
        print("V7-PROOF blocked-row=\(blockedRow.label)")
        shot("201-live-blocked")
        element(app, "unblock-\(masked)").tap()
        confirm(app, "confirmUnblock", "Unblock")
        XCTAssertTrue(waitGone(blockedRow, timeout: 20), describe(app))
        f.tap(); f.typeText("app-ios@mailmasker.dev"); app.buttons["blockButton"].tap()
        let be = element(app, "blockError")
        XCTAssertTrue(be.waitForExistence(timeout: 15), describe(app))
        print("V7-PROOF own-block-refusal=\(be.label)")
        goBack(app)
        // identities: add one, find it, change it, delete it; the default refused
        openSettings(app, "settingsIdentities")
        XCTAssertTrue(element(app, "identitiesTotal").waitForExistence(timeout: 20), describe(app))
        print("V7-PROOF identities-before=\(element(app, "identitiesTotal").label)")
        app.buttons["addIdentityButton"].tap()
        let idAddr = "ios7-id-\(s)@app-ios.mailmasker.dev"
        let em = app.textFields["identityEmail"]; XCTAssertTrue(em.waitForExistence(timeout: 10))
        em.tap(); em.typeText(idAddr)
        let nm = app.textFields["identityName"]; nm.tap(); nm.typeText(" iOS7")
        app.buttons["saveIdentity"].tap()
        XCTAssertTrue(waitGone(em, timeout: 20), describe(app))
        let search = app.searchFields.firstMatch
        for _ in 0..<10 where !search.exists { app.swipeDown() }
        search.tap(); search.typeText("ios7-id-\(s)")
        let idRow = element(app, "identity-\(idAddr)")
        XCTAssertTrue(idRow.waitForExistence(timeout: 20), describe(app))
        shot("202-live-identity-added")
        idRow.tap()
        let rt = app.textFields["identityReplyTo"]; XCTAssertTrue(rt.waitForExistence(timeout: 10))
        rt.tap(); rt.typeText("app-ios@mailmasker.dev")
        app.buttons["saveIdentity"].tap()
        XCTAssertTrue(waitGone(rt, timeout: 20), describe(app))
        idRow.tap()
        XCTAssertTrue(app.textFields["identityReplyTo"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["identityReplyTo"].value as? String, "app-ios@mailmasker.dev")
        let del = app.buttons["deleteIdentity"]
        for _ in 0..<3 where !(del.exists && del.isHittable) { app.swipeUp() }
        del.tap(); confirm(app, "confirmDeleteIdentity", "Delete")
        XCTAssertTrue(waitGone(app.textFields["identityReplyTo"], timeout: 20), describe(app))
        XCTAssertTrue(waitGone(idRow, timeout: 20), describe(app))
        clearSearch(app)
        let def = element(app, "identity-app-ios@mailmasker.dev")
        XCTAssertTrue(def.waitForExistence(timeout: 20), describe(app)); def.tap()
        let d2 = app.buttons["deleteIdentity"]
        for _ in 0..<3 where !(d2.exists && d2.isHittable) { app.swipeUp() }
        d2.tap(); confirm(app, "confirmDeleteIdentity", "Delete")
        let ie = element(app, "identityError")
        XCTAssertTrue(ie.waitForExistence(timeout: 20), describe(app))
        print("V7-PROOF default-delete-refusal=\(ie.label)")
        shot("203-live-identity-default-refused")
        app.buttons["cancelIdentity"].tap(); sleep(1)
        goBack(app)
        // AI approvals: what this suite says
        openSettings(app, "settingsAI")
        let st = element(app, "aiStatus-search")
        XCTAssertTrue(st.waitForExistence(timeout: 20), describe(app))
        print("V7-PROOF ai-search-status=\(st.label)")
        shot("204-live-ai-approvals")
        goBack(app)
        tab(app, "Search")
        sleep(3)
        print("V7-PROOF search-ai-toggle=\(app.switches["useAIToggle"].exists) pointer=\(element(app, "aiPointer").exists)")

        // the footer link of a message to a masked address (sent beforehand: HEARTH_V7_FOOTER_SUBJECT)
        tab(app, "Mail")
        if let subj = env["HEARTH_V7_FOOTER_SUBJECT"], !subj.isEmpty {
            waitForRows(app, [subj])
            row(app, subj).tap()
            let link = app.links.matching(NSPredicate(format: "label CONTAINS 'login.mailmasker.dev/block/'")).firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 20), describe(app))
            shot("205-live-footer-message")
            link.tap()
            let addr = env["HEARTH_V7_FOOTER_TO"] ?? ""
            let b = app.buttons["footerBlock-\(addr.lowercased())"]
            XCTAssertTrue(b.waitForExistence(timeout: 15), describe(app))
            b.tap()
            XCTAssertTrue(waitGone(b, timeout: 20), describe(app))
            shot("206-live-footer-blocked")
            print("V7-PROOF footer-blocked=\(addr)")
            app.buttons["Done"].firstMatch.tap(); sleep(1)
            backToList(app)
        }
        // reply-from: the suite's reply_from
        if let rf = env["HEARTH_RF_STAMP"], !rf.isEmpty {
            waitForRows(app, ["RF masked \(rf)"])
            row(app, "RF masked \(rf)").tap()
            let reply = app.buttons["replyButton"]; XCTAssertTrue(reply.waitForExistence(timeout: 15)); reply.tap()
            waitFrom(app, "replytest-\(rf)@app-ios.mailmasker.dev")
            shot("207-live-reply-from")
            if v7Send {
                let subj = app.textFields["subjectField"]; subj.tap(); subj.typeText(" v7 \(s)")
                app.buttons["sendButton"].tap()
                XCTAssertTrue(waitGone(app.textFields["subjectField"], timeout: 30), describe(app))
                print("V7-PROOF reply-sent subject=Re: RF masked \(rf) v7 \(s)")
            } else { app.buttons["Cancel"].firstMatch.tap() }
        }
    }

    /// The event test46 made with a guest: the invitation sent again, then the event deleted (its guest told).
    func test47_resendAndCleanLive() throws {
        let app = launch()
        try requireSignedIn(app)
        guard let title = env["HEARTH_V7_EVENT"], !title.isEmpty, let calName = env["HEARTH_V7_CALENDAR"] else { throw XCTSkip("no event named") }
        tab(app, "Calendar")
        XCTAssertTrue(app.segmentedControls["calendarMode"].waitForExistence(timeout: 20), describe(app))
        app.buttons["calendarToday"].tap()
        mode(app, "Day")
        let ev = element(app, "event-\(title)")
        XCTAssertTrue(ev.waitForExistence(timeout: 20), describe(app)); ev.tap()
        XCTAssertTrue(element(app, "eventGuest-jeff20170316@gmail.com").waitForExistence(timeout: 15), describe(app))
        if v7Send {
            let again = app.buttons["resendInvitation"]
            for _ in 0..<3 where !(again.exists && again.isHittable) { app.swipeUp() }
            again.tap()
            let rr = element(app, "resendResult")
            XCTAssertTrue(rr.waitForExistence(timeout: 20), describe(app))
            print("V7-PROOF resend=\(rr.label)")
            shot("217-live-resend")
            eventAction(app, "deleteEventButton")
            confirm(app, "confirmDeleteEvent", "Delete")
            XCTAssertTrue(waitGone(element(app, "eventTitle"), timeout: 20), describe(app))
            print("V7-PROOF event-deleted=\(title)")
        }
        app.buttons["calendarsMenu"].tap()
        app.buttons["editCalendarsButton"].firstMatch.tap()
        let mc = app.buttons["manageCalendar-\(calName)"]
        XCTAssertTrue(mc.waitForExistence(timeout: 15), describe(app)); mc.tap()
        app.buttons["deleteCalendar"].tap(); confirm(app, "confirmDeleteCalendar", "Delete for good")
        XCTAssertTrue(waitGone(mc, timeout: 20), describe(app))
        print("V7-PROOF calendar-deleted=\(calName)")
        app.buttons["Done"].firstMatch.tap()
    }

    /// The trash: one card deleted for good, then the rest emptied.
    func test48_contactsTrashLive() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Contacts")
        let menu = app.buttons["contactsFilterMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 20), describe(app)); menu.tap()
        app.buttons["contactsTrashButton"].firstMatch.tap()
        if let who = env["HEARTH_V7_PHOTO_NAME"], !who.isEmpty {
            let d = app.buttons["destroy-\(who)"]
            XCTAssertTrue(d.waitForExistence(timeout: 20), describe(app)); d.tap()
            confirm(app, "confirmDestroy", "Delete for good")
            XCTAssertTrue(waitLabel(element(app, "trashNotice"), contains: "deleted for good", timeout: 20), describe(app))
            print("V7-PROOF destroyed=\(element(app, "trashNotice").label)")
        }
        let empty = app.buttons["emptyTrashButton"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10), describe(app))
        shot("216-live-trash")
        empty.tap(); confirm(app, "confirmEmptyTrash", "Empty the trash")
        XCTAssertTrue(waitLabel(element(app, "trashNotice"), contains: "deleted for good", timeout: 30), describe(app))
        print("V7-PROOF emptied=\(element(app, "trashNotice").label)")
        shot("218-live-trash-emptied")
        app.buttons["Done"].firstMatch.tap()
    }

    func test46_calendarContactsLive() throws {
        let app = launch()
        try requireSignedIn(app)
        let s = stamp
        tab(app, "Calendar")
        XCTAssertTrue(app.segmentedControls["calendarMode"].waitForExistence(timeout: 20), describe(app))
        app.buttons["calendarToday"].tap()
        // invitations: the list answers
        app.buttons["calendarsMenu"].tap()
        app.buttons["invitationsButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Invitations"].waitForExistence(timeout: 15), describe(app))
        sleep(2)
        shot("210-live-invitations")
        app.buttons["Done"].firstMatch.tap(); sleep(1)
        // a second calendar, renamed and recoloured
        app.buttons["calendarsMenu"].tap()
        app.buttons["New calendar"].firstMatch.tap()
        let n = app.alerts.textFields.firstMatch; XCTAssertTrue(n.waitForExistence(timeout: 5))
        n.typeText("iOS7 \(s)"); app.alerts.buttons["Make"].tap(); sleep(3)
        app.buttons["calendarsMenu"].tap()
        app.buttons["editCalendarsButton"].firstMatch.tap()
        let mc = app.buttons["manageCalendar-iOS7 \(s)"]
        XCTAssertTrue(mc.waitForExistence(timeout: 15), describe(app)); mc.tap()
        let cn = app.textFields["calendarNameField"]; XCTAssertTrue(cn.waitForExistence(timeout: 10))
        cn.tap(); cn.typeText(" renamed")
        app.buttons["colour-#e53935"].tap()
        app.buttons["saveCalendar"].tap()
        XCTAssertTrue(waitGone(cn, timeout: 20), describe(app))
        XCTAssertTrue(app.buttons["manageCalendar-iOS7 \(s) renamed"].waitForExistence(timeout: 20), describe(app))
        shot("211-live-calendar-renamed")
        app.buttons["Done"].firstMatch.tap(); sleep(1)
        // an event with a guest outside the suite and a reminder; moved to the new calendar; sent again; deleted
        let title = "iOS7 guests \(s)"
        app.buttons["newEventButton"].firstMatch.tap()
        let t = app.textFields["eventTitleField"]; XCTAssertTrue(t.waitForExistence(timeout: 10))
        t.tap(); t.typeText(title)
        if v7Send {
            let g = app.textFields["guestField"]
            for _ in 0..<3 where !(g.exists && g.isHittable) { app.swipeUp() }
            g.tap(); g.typeText("jeff20170316@gmail.com\n")
            XCTAssertTrue(element(app, "guest-jeff20170316@gmail.com").waitForExistence(timeout: 5))
        }
        let menu = app.buttons["addReminderMenu"]
        let fifteen = app.buttons["15 minutes before"].firstMatch
        for _ in 0..<3 where !fifteen.exists { if menu.isHittable { menu.tap() } else { app.swipeUp() }; _ = fifteen.waitForExistence(timeout: 3) }
        fifteen.tap()
        allowNotifications()
        XCTAssertTrue(element(app, "reminder-15-display").waitForExistence(timeout: 5), describe(app))
        shot("212-live-event-guest-reminder")
        app.buttons["saveEventButton"].tap()
        XCTAssertTrue(waitGone(t, timeout: 30), describe(app))
        let notice = element(app, "calendarNotice")
        if v7Send { XCTAssertTrue(waitLabel(notice, contains: "Invitation mailed to 1 guest", timeout: 20), describe(app)); print("V7-PROOF save-notice=\(notice.label)") }
        mode(app, "Day")
        let ev = element(app, "event-\(title)")
        XCTAssertTrue(ev.waitForExistence(timeout: 20), describe(app)); ev.tap()
        XCTAssertTrue(app.staticTexts["eventTitle"].waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "eventReminder").waitForExistence(timeout: 10), describe(app))
        if v7Send {
            XCTAssertTrue(element(app, "eventGuest-jeff20170316@gmail.com").waitForExistence(timeout: 10), describe(app))
            let again = app.buttons["resendInvitation"]
            for _ in 0..<3 where !(again.exists && again.isHittable) { app.swipeUp() }
            again.tap()
            let rr = element(app, "resendResult")
            XCTAssertTrue(rr.waitForExistence(timeout: 20), describe(app))
            print("V7-PROOF resend=\(rr.label)")
        }
        shot("213-live-event-page")
        // move it to the renamed calendar
        app.buttons["editEventButton"].tap()
        let pick = app.buttons["eventCalendarPicker"].firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 10), describe(app)); pick.tap()
        app.buttons["iOS7 \(s) renamed"].firstMatch.tap()
        app.buttons["saveEventButton"].tap()
        XCTAssertTrue(waitGone(app.textFields["eventTitleField"], timeout: 30), describe(app))
        let cal = element(app, "eventCalendar")
        XCTAssertTrue(waitLabel(cal, contains: "iOS7 \(s) renamed", timeout: 20), "\(cal.label)\n\(describe(app))")
        print("V7-PROOF moved=\(cal.label)")
        shot("214-live-event-moved")
        eventAction(app, "deleteEventButton")
        confirm(app, "confirmDeleteEvent", "Delete")
        sleep(3)
        // the calendar deleted, asked first
        app.buttons["calendarsMenu"].tap()
        app.buttons["editCalendarsButton"].firstMatch.tap()
        let mc2 = app.buttons["manageCalendar-iOS7 \(s) renamed"]
        XCTAssertTrue(mc2.waitForExistence(timeout: 15)); mc2.tap()
        app.buttons["deleteCalendar"].tap(); confirm(app, "confirmDeleteCalendar", "Delete for good")
        XCTAssertTrue(waitGone(mc2, timeout: 20), describe(app))
        app.buttons["Done"].firstMatch.tap(); sleep(1)

        // Contacts: the photo (set on the card beforehand: HEARTH_V7_PHOTO_NAME), taken off; deleted for good; the trash emptied
        tab(app, "Contacts")
        if let who = env["HEARTH_V7_PHOTO_NAME"], !who.isEmpty {
            let c = element(app, "contact-\(who)")
            XCTAssertTrue(c.waitForExistence(timeout: 20), describe(app)); c.tap()
            XCTAssertTrue(element(app, "contactPhoto").waitForExistence(timeout: 20), describe(app))
            shot("215-live-contact-photo")
            app.buttons["removePhotoButton"].tap(); confirm(app, "confirmRemovePhoto", "Remove photo")
            XCTAssertTrue(waitGone(element(app, "contactPhoto"), timeout: 20), describe(app))
            print("V7-PROOF photo-removed=\(who)")
            app.buttons["deleteContactButton"].exists ? app.buttons["deleteContactButton"].tap() : eventAction(app, "deleteContactButton")
            confirm(app, "confirmDeleteContact", "Move to Trash")
            sleep(3)
            back(app)
        }
        app.buttons["contactsFilterMenu"].tap()
        app.buttons["contactsTrashButton"].firstMatch.tap()
        if let who = env["HEARTH_V7_PHOTO_NAME"], !who.isEmpty {
            let d = app.buttons["destroy-\(who)"]
            XCTAssertTrue(d.waitForExistence(timeout: 20), describe(app)); d.tap()
            confirm(app, "confirmDestroy", "Delete for good")
            XCTAssertTrue(waitLabel(element(app, "trashNotice"), contains: "deleted for good", timeout: 20), describe(app))
            print("V7-PROOF destroyed=\(element(app, "trashNotice").label)")
        }
        let empty = app.buttons["emptyTrashButton"]
        if empty.waitForExistence(timeout: 10) {
            empty.tap(); confirm(app, "confirmEmptyTrash", "Empty the trash")
            XCTAssertTrue(waitLabel(element(app, "trashNotice"), contains: "deleted for good", timeout: 30), describe(app))
            print("V7-PROOF emptied=\(element(app, "trashNotice").label)")
        }
        shot("216-live-trash")
        app.buttons["Done"].firstMatch.tap()
    }
}
