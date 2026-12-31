import XCTest

/// 0.8.0: tabs always at their root, the drive's Move to / Copy to, HTML mail and attachments to the drive, the unread
/// filter from the suite, Your space and the attachment folder, and a message's long press (notes, calendar entry).
/// test50-53 run with no suite (CI): the made-up suite answers (`-HearthDemoSuite`). test55 runs against the live
/// suite as the signed-in account.
extension HearthUITests {
    var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// A context-menu item by its identifier, else its label.
    func menuItem(_ app: XCUIApplication, _ id: String, _ label: String) -> XCUIElement {
        let byId = app.buttons[id].firstMatch
        if byId.waitForExistence(timeout: 4) { return byId }
        return app.buttons[label].firstMatch
    }

    func longPress(_ e: XCUIElement) {
        XCTAssertTrue(e.waitForExistence(timeout: 15))
        e.press(forDuration: 1.3)
        sleep(1)
    }

    func messageOpen(_ app: XCUIApplication) -> Bool { element(app, "messageSubject").exists }

    func driveRow(_ app: XCUIApplication, _ name: String) -> XCUIElement { element(app, "drive-\(name)") }

    func pickFolder(_ app: XCUIApplication, _ name: String, action: Bool = true) {
        let f = element(app, "pickFolder-\(name)")
        XCTAssertTrue(f.waitForExistence(timeout: 10), describe(app))
        f.tap()
        sleep(1)
        if action {
            let go = app.buttons["folderPickerAction"].firstMatch
            XCTAssertTrue(go.waitForExistence(timeout: 5), describe(app))
            go.tap()
        }
    }

    func noticeSays(_ app: XCUIApplication, _ s: String, timeout: TimeInterval = 15) -> Bool {
        waitLabel(element(app, "driveNotice"), contains: s, timeout: timeout)
    }

    // MARK: offline

    func test50_tabsAtTheirRootOffline() throws {
        let app = demoSuite()
        // a message open, the Mail tab tapped again: the list
        row(app, "Quarterly numbers").tap()
        XCTAssertTrue(element(app, "messageSubject").waitForExistence(timeout: 15), describe(app))
        tab(app, "Mail")
        XCTAssertTrue(row(app, "Quarterly numbers").waitForExistence(timeout: 10), describe(app))
        if isPhone { XCTAssertFalse(messageOpen(app), describe(app)) }
        shot("300-mail-retap-root")
        // a message open, Drive, then Mail: the list, not the message
        row(app, "Quarterly numbers").tap()
        XCTAssertTrue(element(app, "messageSubject").waitForExistence(timeout: 15), describe(app))
        tab(app, "Drive")
        XCTAssertTrue(driveRow(app, "Albums").waitForExistence(timeout: 15), describe(app))
        tab(app, "Mail")
        XCTAssertTrue(row(app, "Quarterly numbers").waitForExistence(timeout: 10), describe(app))
        if isPhone { XCTAssertFalse(messageOpen(app), describe(app)) }
        // a folder open in Drive, Drive chosen again: its top
        tab(app, "Drive")
        driveRow(app, "Albums").tap()
        XCTAssertTrue(driveRow(app, "a.jpg").waitForExistence(timeout: 10), describe(app))
        XCTAssertFalse(driveRow(app, "Docs").exists)
        tab(app, "Mail")
        tab(app, "Drive")
        XCTAssertTrue(driveRow(app, "Docs").waitForExistence(timeout: 10), describe(app))
        shot("301-drive-root-again")
    }

    /// Every tab chosen twice, the one open chosen again, a page under More twice: iOS 18 ended the app (an
    /// NSInternalInconsistencyException from UINavigationBar's layout) at the second choice of any tab while the
    /// tab's NavigationStack itself was given a new identity (0.10.0 on an iPhone XR, iOS 18.7: Mail, open at
    /// launch, at its first tap). Newer iOS never threw; this walk is the proof on an iOS 18 device or Simulator.
    func test54_tabsChosenAgainOffline() throws {
        let app = demoSuite()
        tab(app, "Mail")
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 10), describe(app))
        for name in ["Drive", "Mail", "Search", "Mail", "Drive", "Search", "Settings", "Mail", "Settings", "Mail"] {
            tab(app, name)
            sleep(1)
            XCTAssertEqual(app.state, .runningForeground, "the app ended at \(name)")
        }
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(row(app, "Quarterly numbers").waitForExistence(timeout: 10), describe(app))
        shot("305-tabs-chosen-again")
    }

    func test51_driveMoveAndCopyOffline() throws {
        let app = demoSuite()
        tab(app, "Drive")
        // Copy to: a name taken there is numbered by the suite
        longPress(driveRow(app, "a.jpg"))
        menuItem(app, "driveCopyTo", "Copy to…").tap()
        shot("310-folder-picker")
        pickFolder(app, "Albums")
        XCTAssertTrue(noticeSays(app, "1 item copied to Albums."), describe(app))
        shot("311-copied")
        // Move to: the name is taken there -- Keep both
        longPress(driveRow(app, "a.jpg"))
        menuItem(app, "driveMoveTo", "Move to…").tap()
        pickFolder(app, "Albums")
        let keep = app.buttons["keepBothButton"].firstMatch
        if !keep.waitForExistence(timeout: 10) { shot("fail-311-keep") }
        XCTAssertTrue(keep.exists, describe(app))
        XCTAssertTrue(textShown(app, "There is already something called a.jpg there"), describe(app))
        shot("312-name-taken")
        sleep(1); keep.tap()
        XCTAssertTrue(noticeSays(app, "1 item moved to Albums."), describe(app))
        XCTAssertTrue(waitGone(driveRow(app, "a.jpg")), describe(app))
        driveRow(app, "Albums").tap()
        XCTAssertTrue(driveRow(app, "a (2).jpg").waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(driveRow(app, "a (3).jpg").exists, describe(app))
        XCTAssertTrue(driveRow(app, "a.jpg").exists, describe(app))
        shot("313-albums-after")
        goBack(app)
        // a copy over the quota: the suite's sentence, nothing copied
        longPress(driveRow(app, "big.iso"))
        menuItem(app, "driveCopyTo", "Copy to…").tap()
        pickFolder(app, "Docs")
        XCTAssertTrue(textShown(app, "would take you over your quota"), describe(app))
        shot("314-quota-refusal")
        app.alerts.buttons["OK"].firstMatch.tap()
        // several at once: Select, a new folder in the picker, Move here
        app.buttons["driveSelect"].firstMatch.tap()
        driveRow(app, "Docs").tap()
        driveRow(app, "big.iso").tap()
        app.buttons["driveBulkMove"].firstMatch.tap()
        let new = app.buttons["folderPickerNew"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 10), describe(app))
        new.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), describe(app))
        name.typeText("Moved here")
        app.alerts.buttons["Make"].firstMatch.tap()
        pickFolder(app, "Moved here")
        XCTAssertTrue(noticeSays(app, "2 items moved to Moved here."), describe(app))
        XCTAssertTrue(waitGone(driveRow(app, "Docs")), describe(app))
        shot("315-moved-several")
    }

    func test52_htmlMailAndAttachmentsOffline() throws {
        let app = demoSuite()
        row(app, "Lunch on Friday?").tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 15), describe(app))
        XCTAssertTrue(web.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Friday'")).firstMatch.waitForExistence(timeout: 10), describe(app))
        XCTAssertFalse(web.staticTexts["evil"].exists)
        // remote images wait for the person (0.10.0: Roundcube's bar)
        XCTAssertTrue(element(app, "remoteContentBanner").waitForExistence(timeout: 10), describe(app))
        shot("320-html-images-blocked")
        app.buttons["remoteAllowButton"].firstMatch.tap()
        XCTAssertTrue(waitGone(element(app, "remoteContentBanner")), describe(app))
        // the inline logo is not an attachment; the PDF and the text are
        XCTAssertTrue(element(app, "attachment-2").exists, describe(app))
        XCTAssertTrue(element(app, "attachment-3").exists, describe(app))
        XCTAssertFalse(element(app, "attachment-1").exists, describe(app))
        shot("321-html-and-attachments")
        // Save all to Drive: into Email Attachments (made), then Open in Drive switches tabs
        let all = app.buttons["saveAllToDrive"].firstMatch
        for _ in 0..<3 where !all.isHittable { app.swipeUp() }
        all.tap()
        let open = app.buttons["openInDriveButton"].firstMatch
        if !open.waitForExistence(timeout: 20) { shot("fail-322") }
        XCTAssertTrue(textShown(app, "2 files are in Email Attachments."), describe(app))
        shot("322-saved-to-drive")
        sleep(1); open.tap()
        XCTAssertTrue(driveRow(app, "menu.pdf").waitForExistence(timeout: 15), describe(app))
        XCTAssertTrue(driveRow(app, "notes.txt").exists, describe(app))
        XCTAssertTrue(app.navigationBars["Email Attachments"].exists, describe(app))
        shot("323-open-in-drive")
        // back to Mail: the list
        tab(app, "Mail")
        XCTAssertTrue(row(app, "Lunch on Friday?").waitForExistence(timeout: 10), describe(app))
        if isPhone { XCTAssertFalse(messageOpen(app), describe(app)) }
        // the same file again: numbered, not replaced
        row(app, "Lunch on Friday?").tap()
        let one = app.buttons["attachmentToDrive-2"].firstMatch
        XCTAssertTrue(one.waitForExistence(timeout: 15), describe(app))
        for _ in 0..<3 where !one.isHittable { app.swipeUp() }
        one.tap()
        XCTAssertTrue(textShown(app, "menu (2).pdf is in Email Attachments."), describe(app))
        app.alerts.buttons["OK"].firstMatch.tap()
        // Download: the share sheet (Save to Files)
        app.buttons["attachmentDownload-3"].firstMatch.tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        let shown = sheet.waitForExistence(timeout: 10) || app.buttons["Save to Files"].firstMatch.exists || app.staticTexts["notes.txt"].firstMatch.exists
        shot("324-download-share-sheet")
        XCTAssertTrue(shown, describe(app))
        for _ in 0..<3 where app.otherElements["ActivityListView"].firstMatch.exists {
            let close = app.otherElements["ActivityListView"].buttons.matching(NSPredicate(format: "label IN {'Close', 'close', 'Done'} OR identifier CONTAINS 'Close'")).firstMatch
            if close.exists { close.tap() } else { app.otherElements["ActivityListView"].firstMatch.swipeDown(velocity: .fast) }
            sleep(2)
        }
        // the text instead of the HTML
        app.buttons["messageMore"].firstMatch.tap()
        menuItem(app, "plainToggle", "Show as plain text").tap()
        XCTAssertTrue(waitLabel(element(app, "messageText"), contains: "The menu is attached"), describe(app))
        shot("325-plain-text")
    }

    func test53_unreadSpaceAndLongPressOffline() throws {
        let app = demoSuite()
        // Unread from the suite: one the device never had
        let unread = app.segmentedControls["mailFilter"].buttons["Unread"]
        XCTAssertTrue(unread.waitForExistence(timeout: 15), describe(app))
        unread.tap()
        XCTAssertTrue(row(app, "An old unread one from the suite").waitForExistence(timeout: 15), describe(app))
        XCTAssertFalse(row(app, "Minutes of the meeting").exists)
        shot("330-unread-from-suite")
        app.segmentedControls["mailFilter"].buttons["All"].tap()
        XCTAssertTrue(row(app, "Minutes of the meeting").waitForExistence(timeout: 10), describe(app))
        // Your space and the attachment folder
        tab(app, "Settings")
        let mail = element(app, "space-Mail")
        XCTAssertTrue(mail.waitForExistence(timeout: 15), describe(app))
        XCTAssertTrue(mail.label.contains("of 100 GB used (2.2 %)"), mail.label)
        XCTAssertTrue(element(app, "space-Drive").label.contains("No limit"), element(app, "space-Drive").label)
        shot("331-your-space")
        let folder = element(app, "settingsAttachmentFolder")
        for _ in 0..<3 where !(folder.exists && folder.isHittable) { app.swipeUp() }
        XCTAssertTrue(folder.label.contains("Email Attachments"), folder.label)
        folder.tap()
        pickFolder(app, "Albums")
        XCTAssertTrue(waitLabel(element(app, "settingsAttachmentFolder"), contains: "Albums"), describe(app))
        shot("332-attachment-folder")
        element(app, "attachmentFolderReset").tap()
        XCTAssertTrue(waitLabel(element(app, "settingsAttachmentFolder"), contains: "Email Attachments"), describe(app))
        // long press: the AI's suggestion for this message -- Edit calendar entry, saved with save-suggestion
        tab(app, "Mail")
        longPress(row(app, "Lunch on Friday?"))
        menuItem(app, "editCalendarEntry", "Edit calendar entry").tap()
        let title = app.textFields["eventTitleField"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), describe(app))
        XCTAssertEqual(title.value as? String, "Lunch with Sender 2")
        XCTAssertEqual(app.textFields["eventLocationField"].firstMatch.value as? String, "The corner cafe")
        XCTAssertTrue(app.navigationBars["Edit calendar entry"].exists, describe(app))
        shot("333-edit-calendar-entry")
        app.buttons["saveEventButton"].firstMatch.tap()
        XCTAssertTrue(waitLabel(element(app, "toast"), contains: "Saved to your calendar"), describe(app))
        // no suggestion: Create calendar entry, filled in by rules
        longPress(row(app, "Your order has shipped"))
        menuItem(app, "createCalendarEntry", "Create calendar entry").tap()
        XCTAssertTrue(title.waitForExistence(timeout: 15), describe(app))
        XCTAssertEqual(title.value as? String, "Your order has shipped")
        XCTAssertTrue(app.navigationBars["New event"].exists, describe(app))
        shot("334-create-calendar-entry")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        // Add to Notes
        longPress(row(app, "Quarterly numbers"))
        menuItem(app, "addToNotes", "Add to Notes").tap()
        XCTAssertTrue(waitLabel(element(app, "toast"), contains: "Added to Notes: Quarterly numbers"), describe(app))
        shot("335-added-to-notes")
        // Add to Notes and edit: Notes, the editor on the new note; saved, Mail shows the list
        sleep(3)
        longPress(row(app, "Quarterly numbers"))
        menuItem(app, "addToNotesEdit", "Add to Notes and edit").tap()
        let noteTitle = app.textFields["noteTitleField"].firstMatch
        XCTAssertTrue(noteTitle.waitForExistence(timeout: 15), describe(app))
        XCTAssertEqual(noteTitle.value as? String, "Quarterly numbers")
        shot("336-note-editor")
        app.buttons["saveNoteButton"].firstMatch.tap()
        XCTAssertTrue(waitGone(noteTitle), describe(app))
        XCTAssertTrue(element(app, "noteTitle").waitForExistence(timeout: 10), describe(app))
        tab(app, "Mail")
        XCTAssertTrue(row(app, "Quarterly numbers").waitForExistence(timeout: 10), describe(app))
        XCTAssertFalse(element(app, "noteTitle").exists, describe(app))
        shot("337-mail-after-note")
    }
}

// MARK: live (0.8.0), as the signed-in account: HEARTH_V8_SUBJECT names an HTML message with an inline image, a remote
// one and a PDF in its INBOX; HEARTH_V8_STAMP names the folder made for the copy and move
extension HearthUITests {
    func test55_htmlDriveAndLongPressLive() throws {
        let app = launch()
        try requireSignedIn(app)
        guard let subj = env["HEARTH_V8_SUBJECT"], !subj.isEmpty else { throw XCTSkip("no HEARTH_V8_SUBJECT") }
        let s = env["HEARTH_V8_STAMP"] ?? stamp
        tab(app, "Mail")
        // Unread from the suite
        let unread = app.segmentedControls["mailFilter"].buttons["Unread"]
        XCTAssertTrue(unread.waitForExistence(timeout: 20), describe(app))
        unread.tap()
        waitForRows(app, [subj])
        print("V8-PROOF unread-rows=\(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'mailRow-'")).count)")
        shot("400-live-unread")
        app.segmentedControls["mailFilter"].buttons["All"].tap()
        // the HTML, its remote image held back, the inline one shown
        row(app, subj).tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 20), describe(app))
        XCTAssertTrue(web.staticTexts.matching(NSPredicate(format: "label CONTAINS 'formatted'")).firstMatch.waitForExistence(timeout: 15), describe(app))
        XCTAssertTrue(element(app, "remoteImagesBar").exists, describe(app))
        let atts = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attachmentToDrive-'"))
        print("V8-PROOF attachments=\(atts.count) inline-image-as-file=\(app.staticTexts["shot.png"].exists)")
        shot("401-live-html-blocked")
        app.buttons["loadImagesButton"].firstMatch.tap()
        XCTAssertTrue(waitGone(element(app, "remoteImagesBar")), describe(app))
        sleep(3)
        shot("402-live-html-images")
        // Save to Drive: Email Attachments made when missing; Open in Drive switches tabs
        let pdf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attachmentToDrive-'")).element(boundBy: atts.count - 1)
        for _ in 0..<3 where !pdf.isHittable { app.swipeUp() }
        pdf.tap()
        let open = app.buttons["openInDriveButton"].firstMatch
        if !open.waitForExistence(timeout: 40) { shot("fail-403"); print("V8-FAIL \(element(app, "attachmentError").exists ? element(app, "attachmentError").label : "-")") }
        let saidFirst = app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        print("V8-PROOF saved=\(saidFirst)")
        shot("403-live-saved")
        sleep(1); open.tap()
        XCTAssertTrue(driveRow(app, "ios8-menu.pdf").waitForExistence(timeout: 20), describe(app))
        XCTAssertTrue(app.navigationBars["Email Attachments"].exists, describe(app))
        shot("404-live-open-in-drive")
        tab(app, "Mail")
        XCTAssertTrue(row(app, subj).waitForExistence(timeout: 15), describe(app))
        if isPhone { XCTAssertFalse(messageOpen(app)) }
        // again: numbered
        row(app, subj).tap()
        let pdf2 = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attachmentToDrive-'")).element(boundBy: atts.count - 1)
        XCTAssertTrue(pdf2.waitForExistence(timeout: 20))
        for _ in 0..<3 where !pdf2.isHittable { app.swipeUp() }
        pdf2.tap()
        XCTAssertTrue(textShown(app, "ios8-menu (2).pdf is in Email Attachments.", timeout: 40), describe(app))
        print("V8-PROOF saved-again=ios8-menu (2).pdf")
        app.alerts.buttons["OK"].firstMatch.tap()
        // Drive: a folder, Copy to it, then Move with the name taken -- Keep both
        tab(app, "Drive")
        let folder = "8-ios-\(s)"
        app.buttons["driveAddMenu"].firstMatch.tap()
        app.buttons["newFolderButton"].firstMatch.tap()
        let nf = app.alerts.textFields.firstMatch
        XCTAssertTrue(nf.waitForExistence(timeout: 5)); nf.typeText(folder)
        app.buttons["nameOK"].firstMatch.tap()
        XCTAssertTrue(driveRow(app, folder).waitForExistence(timeout: 20), describe(app))
        let ea = driveRow(app, "Email Attachments")
        for _ in 0..<6 where !(ea.exists && ea.isHittable) { app.swipeUp() }
        ea.tap()
        longPress(driveRow(app, "ios8-menu.pdf"))
        menuItem(app, "driveCopyTo", "Copy to…").tap()
        pickFolder(app, folder)
        XCTAssertTrue(noticeSays(app, "copied", timeout: 30), describe(app))
        print("V8-PROOF copy=\(element(app, "driveNotice").label)")
        shot("405-live-copied")
        longPress(driveRow(app, "ios8-menu.pdf"))
        menuItem(app, "driveMoveTo", "Move to…").tap()
        pickFolder(app, folder)
        let keep = app.buttons["keepBothButton"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 30), describe(app))
        print("V8-PROOF clash=\(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))")
        shot("406-live-name-taken")
        sleep(1); keep.tap()
        XCTAssertTrue(noticeSays(app, "moved", timeout: 30), describe(app))
        print("V8-PROOF move=\(element(app, "driveNotice").label)")
        tab(app, "Drive")
        let f = driveRow(app, folder)
        for _ in 0..<6 where !(f.exists && f.isHittable) { app.swipeUp() }
        f.tap()
        XCTAssertTrue(driveRow(app, "ios8-menu.pdf").waitForExistence(timeout: 20), describe(app))
        XCTAssertTrue(driveRow(app, "ios8-menu (2).pdf").exists, describe(app))
        shot("407-live-folder-after")
        // Your space
        tab(app, "Settings")
        let space = element(app, "space-Mail")
        XCTAssertTrue(space.waitForExistence(timeout: 20), describe(app))
        print("V8-PROOF space-mail=\(space.label) space-drive=\(element(app, "space-Drive").label)")
        shot("408-live-space")
        // long press: Add to Notes, a calendar entry by rules (not saved), Add to Notes and edit
        tab(app, "Mail")
        longPress(row(app, subj))
        menuItem(app, "addToNotes", "Add to Notes").tap()
        XCTAssertTrue(waitLabel(element(app, "toast"), contains: "Added to Notes", timeout: 20), describe(app))
        sleep(3)
        longPress(row(app, subj))
        menuItem(app, "createCalendarEntry", "Create calendar entry").tap()
        let title = app.textFields["eventTitleField"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), describe(app))
        print("V8-PROOF event-title=\(title.value as? String ?? "-") start=\(element(app, "eventStart").label)")
        shot("409-live-calendar-entry")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        longPress(row(app, subj))
        menuItem(app, "addToNotesEdit", "Add to Notes and edit").tap()
        let nt = app.textFields["noteTitleField"].firstMatch
        XCTAssertTrue(nt.waitForExistence(timeout: 20), describe(app))
        shot("410-live-note-editor")
        app.buttons["saveNoteButton"].firstMatch.tap()
        XCTAssertTrue(waitGone(nt, timeout: 20), describe(app))
        tab(app, "Mail")
        XCTAssertTrue(row(app, subj).waitForExistence(timeout: 15), describe(app))
        shot("411-live-mail-after-note")
        print("V8-PROOF done")
    }
}
