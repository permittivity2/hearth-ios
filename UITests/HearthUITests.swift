import XCTest

/// Runs against a real suite: the base domain, the address and a file holding the password come from the
/// environment (`TEST_RUNNER_HEARTH_DOMAIN`, `TEST_RUNNER_HEARTH_USER`, `TEST_RUNNER_HEARTH_PASS_FILE` on the
/// xcodebuild line). Without them the live tests skip and only the offline ones run. The password is typed into the
/// suite's own page and never logged; nothing here prints a text field's value.
@MainActor
final class HearthUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var domain: String? { env["HEARTH_DOMAIN"].flatMap { $0.isEmpty ? nil : $0 } }
    var user: String? { env["HEARTH_USER"].flatMap { $0.isEmpty ? nil : $0 } }
    var password: String? {
        guard let p = env["HEARTH_PASS_FILE"], let s = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var stamp: String { env["HEARTH_STAMP"] ?? String(Int(Date().timeIntervalSince1970)) }
    /// How much longer to wait than on a Mac at the desk: `HEARTH_WAIT_SCALE` (CI sets 3 through
    /// `TEST_RUNNER_HEARTH_WAIT_SCALE`: a hosted runner's cold Simulator is several times slower). 1 when unset, so a
    /// local run is no slower; a test that fails stays failed, only later.
    var waitScale: Double { max(1, Double(env["HEARTH_WAIT_SCALE"] ?? "") ?? 1) }
    /// A timeout scaled for the machine (`waitScale`).
    func w(_ t: TimeInterval) -> TimeInterval { t * waitScale }

    override func setUp() async throws { continueAfterFailure = false }

    func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        if let dir = env["HEARTH_SHOTS_DIR"] {
            let idiom = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(idiom)-\(name).png"))
        }
    }

    func launch(reset: Bool = false, lock: Bool = false, offline: Bool = false, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = (reset ? ["-HearthResetState"] : []) + ["-HearthLock", lock ? "on" : "off"] + (offline ? ["-HearthSimulateOffline"] : []) + extra
        // `HEARTH_SIGNIN_MODE=private|safari` picks the sign-in sheet for the run (item 10's proof)
        if let m = env["HEARTH_SIGNIN_MODE"] { app.launchArguments += ["-HearthSignInMode", m] }
        app.launch()
        return app
    }

    /// Labels of buttons and static texts only (never field values), for a failure message.
    func describe(_ app: XCUIApplication) -> String {
        let b = (0..<min(app.buttons.count, 30)).map { app.buttons.element(boundBy: $0) }.filter { $0.exists }.map { $0.label }
        let t = (0..<min(app.staticTexts.count, 30)).map { app.staticTexts.element(boundBy: $0) }.filter { $0.exists }.map { $0.label }
        return "buttons: \(b)\ntexts: \(t)"
    }

    // MARK: offline

    func test00_onboardingAndConnectLink() throws {
        let app = launch(reset: true)
        // the first launch after an install can take a while on a cold Simulator
        if !app.textFields["domainField"].waitForExistence(timeout: 30) { shot("fail-onboarding") }
        XCTAssertTrue(app.textFields["domainField"].exists, describe(app))
        XCTAssertFalse(app.buttons["signInButton"].isEnabled)
        shot("01-onboarding")
        // the connect link fills the suite and the address
        let link = URL(string: "hearth://connect?bd=example.org&u=ann%40example.org")!
        app.open(link)
        app.activate()
        let field = app.textFields["domainField"]
        let filled = NSPredicate(format: "value == %@", "example.org")
        expectation(for: filled, evaluatedWith: field)
        waitForExpectations(timeout: w(10))
        XCTAssertTrue(app.buttons["signInButton"].isEnabled)
        shot("02-connect-link-filled")
    }

    // MARK: the real sign-in

    func test01_realSignIn() throws {
        guard let domain, let user, let password else { throw XCTSkip("no live suite configured") }
        let app = launch(reset: true)
        let domainField = app.textFields["domainField"]
        XCTAssertTrue(domainField.waitForExistence(timeout: 10))
        domainField.tap(); domainField.typeText(domain)
        let email = app.textFields["emailField"]
        email.tap(); email.typeText(user)
        app.buttons["signInButton"].tap()
        let mailList = app.descendants(matching: .any)["mailList"]
        let (signedIn, allowed) = webSignIn(app, user: user, password: password, retryButton: "signInButton", until: mailList)
        let mode = env["HEARTH_SIGNIN_MODE"] ?? "default"

        // back in the app, in the lists
        if !mailList.waitForExistence(timeout: 20) { shot("fail-after-sign-in") }
        XCTAssertTrue(mailList.exists, "not in the lists after sign-in\n\(describe(app))")
        sleep(2)
        shot("06-home-after-sign-in-\(mode)")
        print("SIGNIN-PROOF mode=\(mode) password-asked=\(signedIn) consent-page=\(allowed)")
    }

    /// The suite's sign-in in the web sheet: iOS's alert (a sheet shared with Safari), the login page (the password
    /// typed, never printed), the consent page; until `done` shows. (asked the password, saw the consent page)
    @discardableResult
    func webSignIn(_ app: XCUIApplication, user: String, password: String, retryButton: String, until done: XCUIElement) -> (Bool, Bool) {
        let mode = env["HEARTH_SIGNIN_MODE"] ?? "default"

        // the system's consent alert: "<App> Wants to Use <login> to Sign In" -- shown for a sheet shared with
        // Safari, never for a private one
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let cont = springboard.buttons["Continue"]
        if cont.waitForExistence(timeout: mode == "private" ? 8 : 20) {
            sleep(1)
            shot("03-system-consent-alert-\(mode)")
            print("SIGNIN-PROOF mode=\(mode) system-alert=shown alert-hittable=\(cont.isHittable)")
            cont.tap()
        } else {
            shot("03-no-system-alert-\(mode)")
            print("SIGNIN-PROOF mode=\(mode) system-alert=absent")
        }

        // the suite's pages in the web sheet: the sign-in page (unless Safari's cookie still has a session), then
        // the consent page "Allow <App>?" (unless this app was allowed before); then back in the app
        let safari = XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")
        var signedIn = false, allowed = false
        let deadline = Date().addingTimeInterval(120)
        var retried = false
        var allowTries = 0
        while !done.exists && Date() < deadline {
            // a client the suite removed: the login says so in the sheet; closing it makes the app register afresh
            if !retried, safari.staticTexts["Unknown OAuth client."].exists || app.staticTexts["Unknown OAuth client."].exists {
                shot("03b-unknown-client-\(mode)")
                let close = safari.buttons["Cancel"].exists ? safari.buttons["Cancel"] : safari.buttons["Close"]
                if close.exists { close.tap() } else { app.buttons["Close"].firstMatch.tap() }
                sleep(2)
                app.buttons[retryButton].tap()
                if cont.waitForExistence(timeout: 5) { cont.tap() }
                retried = true
                print("SIGNIN-PROOF stale client: closed and signed in again")
            }
            for host in [app, safari] {
                let pass = host.secureTextFields.firstMatch
                let allow = host.webViews.buttons["Allow"].firstMatch
                if !signedIn && pass.exists {
                    _ = host.webViews.buttons["Sign in"].firstMatch.waitForExistence(timeout: 20)
                    sleep(2)
                    shot("04-login-page-\(mode)")
                    let emailWeb = host.webViews.textFields.firstMatch
                    if emailWeb.exists, (emailWeb.value as? String ?? "").isEmpty || (emailWeb.value as? String) == "Email" {
                        emailWeb.tap(); sleep(1); emailWeb.typeText(user)
                    }
                    pass.tap()
                    sleep(1)
                    if !(pass.value(forKey: "hasKeyboardFocus") as? Bool ?? false) { pass.tap(); sleep(1) }
                    pass.typeText(password)
                    let signIn = host.webViews.buttons["Sign in"].firstMatch
                    if signIn.exists { signIn.tap() } else { pass.typeText("\n") }
                    signedIn = true
                    sleep(2)
                } else if allow.exists && allowTries < 4 {
                    // again while the page stays: iOS's "Save Password?" (seen on the iPad) sits centred over the
                    // sheet and swallows the tap; XCTest cannot reach it by name from here, so from the second try its
                    // Not Now (left of centre, below it) is tapped by position first
                    if allowTries > 0 && UIDevice.current.userInterfaceIdiom == .pad {
                        shot("05b-save-password-prompt")
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -75, dy: 100)).tap()
                        print("SIGNIN-PROOF save-password prompt: Not Now tapped by position")
                        sleep(2)
                    }
                    sleep(1)
                    if !allowed { shot("05-suite-consent-page") }
                    if allow.exists { allow.tap() }
                    allowed = true
                    allowTries += 1
                    sleep(2)
                }
            }
            sleep(1)
        }

        return (signedIn, allowed)
    }

    // MARK: the lists (signed in by test01)

    func requireSignedIn(_ app: XCUIApplication) throws {
        guard domain != nil else { throw XCTSkip("no live suite configured") }
        if !app.tabBars.buttons["Mail"].waitForExistence(timeout: 15) && !app.buttons["Mail"].exists {
            throw XCTSkip("not signed in")
        }
    }

    /// A tab by name; on an iPhone Chat and Settings sit under More (six tabs).
    func tab(_ app: XCUIApplication, _ name: String) {
        let t = app.tabBars.buttons[name]
        if t.exists { t.tap(); return }
        let more = app.tabBars.buttons["More"]
        // an iPad (0.6.0): "More" of the top bar is a section -- a menu of Calendar, Contacts and Chat
        if UIDevice.current.userInterfaceIdiom == .pad, !app.buttons[name].exists, app.buttons["More"].exists {
            app.buttons["More"].firstMatch.tap()
            let item = app.buttons[name].firstMatch
            if item.waitForExistence(timeout: 3) { item.tap(); return }
            shot("fail-more-pad-\(name)")
        }
        if more.exists {
            // More shows the page it showed last; a second tap on it goes back to its list
            for _ in 0..<3 {
                more.tap()
                let cell = app.cells.staticTexts[name].firstMatch
                if cell.waitForExistence(timeout: 3) { cell.tap(); return }
            }
            shot("fail-more-\(name)")
        }
        app.buttons[name].firstMatch.tap()
    }

    func test02_mailSendToSelfAndRead() throws {
        guard let user else { throw XCTSkip("no live suite configured") }
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        let compose = app.buttons["composeButton"]
        XCTAssertTrue(compose.waitForExistence(timeout: 20), describe(app))
        compose.tap()
        let to = app.textFields["toField"]
        XCTAssertTrue(to.waitForExistence(timeout: 10))
        to.tap(); to.typeText(user)
        let subject = "Hello from the iOS app \(stamp)"
        let s = app.textFields["subjectField"]
        if !s.waitForExistence(timeout: 5) { shot("fail-send-subject"); print("FAIL-SEND \(describe(app))") }
        s.tap(); s.typeText(subject)
        let body = app.textViews["bodyField"]; body.tap(); body.typeText("Sent by the UI test on the Simulator.")
        shot("07-compose")
        app.buttons["sendButton"].tap()
        // it arrives: pull to refresh until it does
        let row = app.staticTexts[subject]
        let list = app.descendants(matching: .any)["mailList"]
        for _ in 0..<12 where !row.exists {
            sleep(5)
            list.swipeDown()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the mail did not arrive\n\(describe(app))")
        shot("08-inbox-with-mail")
        row.tap()
        XCTAssertTrue(app.staticTexts["messageSubject"].waitForExistence(timeout: 20))
        sleep(1)
        shot("09-message")
        // reply opens prefilled
        app.buttons["replyButton"].tap()
        XCTAssertTrue(app.textFields["subjectField"].waitForExistence(timeout: 10))
        shot("10-reply")
        app.buttons["Cancel"].tap()
    }

    func test03_mailSearch() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        let list = app.descendants(matching: .any)["mailList"]
        XCTAssertTrue(list.waitForExistence(timeout: 20))
        list.swipeDown()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("Hello\n")
        sleep(4)
        shot("11-mail-search")
    }

    func test04_notesCreateAndRead() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Notes")
        let new = app.buttons["newNoteButton"]
        XCTAssertTrue(new.waitForExistence(timeout: 20))
        sleep(2)
        shot("12-notes-list")
        new.tap()
        let title = "iOS note \(stamp)"
        let t = app.textFields["noteTitleField"]; XCTAssertTrue(t.waitForExistence(timeout: 10))
        t.tap(); t.typeText(title)
        let b = app.textViews["noteBodyEditor"]; b.tap(); b.typeText("## Written on the Simulator\n\n- one\n- **two**\n")
        shot("13-note-editor")
        app.buttons["saveNoteButton"].tap()
        let row = app.staticTexts[title]
        XCTAssertTrue(row.waitForExistence(timeout: 20), describe(app))
        row.tap()
        XCTAssertTrue(app.staticTexts["noteTitle"].waitForExistence(timeout: 20))
        sleep(1)
        shot("14-note-read")
    }

    func test05_driveBrowseOpenAndFolder() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Drive")
        let list = app.descendants(matching: .any)["driveList"]
        XCTAssertTrue(list.waitForExistence(timeout: 20))
        sleep(3)
        shot("15-drive")
        // a new folder
        app.buttons["driveAddMenu"].tap()
        app.buttons["newFolderButton"].tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        let folder = "iOS folder \(stamp)"
        name.typeText(folder)
        app.alerts.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts[folder].waitForExistence(timeout: 20), describe(app))
        // open an image in Quick Look
        let photo = app.staticTexts["ios-test-photo.png"]
        if photo.waitForExistence(timeout: 5) {
            photo.tap()
            sleep(4)
            shot("16-quicklook-image")
            let done = app.buttons["Done"]
            if done.exists { done.tap() } else { app.swipeDown() }
        }
        let pdf = app.staticTexts["ios-test.pdf"]
        if pdf.waitForExistence(timeout: 5) {
            pdf.tap()
            sleep(4)
            shot("17-quicklook-pdf")
            let done = app.buttons["Done"]
            if done.exists { done.tap() } else { app.swipeDown() }
        }
        // into the new folder
        app.staticTexts[folder].tap()
        sleep(2)
        shot("18-drive-subfolder")
    }

    func test07_lockOnColdStart() throws {
        let app = launch(lock: true)
        try requireSignedIn(app)
        // the system's passcode / Face ID sheet comes over the lock screen; the lock screen stays under it
        XCTAssertTrue(app.buttons["unlockButton"].waitForExistence(timeout: 10), describe(app))
        sleep(2)
        shot("20-lock-prompt")
    }

    func test08_offlineCopyAndOutbox() throws {
        guard let user else { throw XCTSkip("no live suite configured") }
        // offline: the lists come from the copy on the device, a sent message waits in the outbox
        var app = launch(offline: true)
        try requireSignedIn(app)
        tab(app, "Mail")
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Offline'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20), describe(app))
        shot("21-offline-mail-from-copy")
        app.buttons["composeButton"].tap()
        let to = app.textFields["toField"]; XCTAssertTrue(to.waitForExistence(timeout: 10))
        to.tap(); to.typeText(user)
        let subject = "Outbox test \(stamp)"
        let s = app.textFields["subjectField"]
        if !s.waitForExistence(timeout: 5) { shot("fail-send-subject"); print("FAIL-SEND \(describe(app))") }
        s.tap(); s.typeText(subject)
        app.buttons["sendButton"].tap()
        let banner = app.buttons["outboxBanner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 15), describe(app))
        shot("22-offline-outbox-waiting")
        tab(app, "Notes")
        sleep(2)
        shot("23-offline-notes-from-copy")
        tab(app, "Drive")
        sleep(2)
        shot("24-offline-drive-from-copy")
        app.terminate()
        // back online: the outbox goes out at start and the message arrives
        app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        let row = app.staticTexts[subject]
        let list = app.descendants(matching: .any)["mailList"]
        for _ in 0..<12 where !row.exists { sleep(5); list.swipeDown() }
        XCTAssertTrue(row.exists, "the outbox message did not arrive\n\(describe(app))")
        XCTAssertFalse(app.buttons["outboxBanner"].exists)
        shot("25-outbox-sent-after-reconnect")
    }

    func test09_newMailNotification() throws {
        guard let user else { throw XCTSkip("no live suite configured") }
        let app = XCUIApplication()
        app.launchArguments = ["-HearthLock", "off", "-HearthNotifyOnForeground"]
        app.launch()
        try requireSignedIn(app)
        // the launch argument switches the notifications on; the system asks once
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        // a mail to itself; the check on coming back finds it past the kept cursor
        tab(app, "Mail")
        app.buttons["composeButton"].tap()
        let to = app.textFields["toField"]; XCTAssertTrue(to.waitForExistence(timeout: 10))
        to.tap(); to.typeText(user)
        let subject = "Notify test \(stamp)"
        let s = app.textFields["subjectField"]
        if !s.waitForExistence(timeout: 5) { shot("fail-send-subject"); print("FAIL-SEND \(describe(app))") }
        s.tap(); s.typeText(subject)
        app.buttons["sendButton"].tap()
        sleep(12)
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
        let seen = banner.waitForExistence(timeout: 15)
        shot("26-new-mail-notification")
        XCTAssertTrue(seen, "no notification banner")
    }

    func test06_settings() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Settings")
        if !app.navigationBars["Settings"].waitForExistence(timeout: 10) { shot("fail-19-settings"); print("FAIL-06 navbars=\(app.navigationBars.allElementsBoundByIndex.map(\.identifier)) \(describe(app))") }
        XCTAssertTrue(app.navigationBars["Settings"].exists)
        sleep(1)
        shot("19-settings")
        app.swipeUp()
        XCTAssertTrue(app.buttons["signOutButton"].waitForExistence(timeout: 5))
    }

    // MARK: 0.2.0: read state, archive, select, theme, share, search, the editor

    func row(_ app: XCUIApplication, _ subject: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "mailRow-\(subject)").firstMatch
    }

    func isUnread(_ e: XCUIElement) -> Bool { (e.value as? String ?? "").contains("unread") }

    /// The number on the Mail tab's badge (0 when none).
    func mailBadge(_ app: XCUIApplication) -> Int {
        let t = app.tabBars.buttons["Mail"].exists ? app.tabBars.buttons["Mail"] : app.buttons["Mail"].firstMatch
        // an iPhone's tab bar says it in the value, an iPad's top bar in the label
        let v = ((t.value as? String) ?? "") + " " + t.label
        print("BADGE-RAW value=\(t.value ?? "nil") label=\(t.label)")
        return Int(v.filter(\.isNumber)) ?? 0
    }

    func send(_ app: XCUIApplication, to: String, subject: String) {
        app.buttons["composeButton"].tap()
        let toField = app.textFields["toField"]; XCTAssertTrue(toField.waitForExistence(timeout: 10))
        sleep(1)
        if !toField.exists {
            // the sheet went away by itself (seen once when Write came while the last sheet was still closing):
            // evidence, then once more
            shot("fail-compose-vanished")
            print("COMPOSE-VANISHED \(describe(app))")
            app.buttons["composeButton"].tap()
            XCTAssertTrue(toField.waitForExistence(timeout: 10))
        }
        toField.tap(); toField.typeText(to)
        let s = app.textFields["subjectField"]
        if !s.waitForExistence(timeout: 5) { shot("fail-send-subject"); print("FAIL-SEND \(describe(app))") }
        s.tap(); s.typeText(subject)
        app.buttons["sendButton"].tap()
        // the sheet stays until the suite has the message; the next Write must wait for it to be gone (a sheet
        // still closing takes the next one with it)
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.textFields["toField"]); waitForExpectations(timeout: 30)
        sleep(1)
    }

    func waitForRows(_ app: XCUIApplication, _ subjects: [String]) {
        let list = app.descendants(matching: .any)["mailList"]
        for _ in 0..<15 where !subjects.allSatisfy({ row(app, $0).exists }) { sleep(4); list.swipeDown() }
        for s in subjects { XCTAssertTrue(row(app, s).waitForExistence(timeout: 5), "\(s) did not arrive\n\(describe(app))") }
    }

    func backToList(_ app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .phone { app.navigationBars.buttons.element(boundBy: 0).tap() }
    }

    func test10_readStateArchiveAndSelect() throws {
        guard let user else { throw XCTSkip("no live suite configured") }
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        XCTAssertTrue(app.buttons["composeButton"].waitForExistence(timeout: 20))
        let a = "Batch A \(stamp)", b = "Batch B \(stamp)", c = "Batch C \(stamp)"
        for s in [a, b, c] { send(app, to: user, subject: s) }
        waitForRows(app, [a, b, c])
        sleep(2)
        // item 6: the unread dot and bold
        XCTAssertTrue(isUnread(row(app, a)))
        shot("30-unread-dots")

        // item 1: open, go back -- read at once, the badge one less, no refresh
        let before = mailBadge(app)
        row(app, a).tap()
        XCTAssertTrue(app.staticTexts["messageSubject"].waitForExistence(timeout: 20))
        sleep(1)
        backToList(app)
        let ra = row(app, a)
        XCTAssertTrue(ra.waitForExistence(timeout: 5))
        XCTAssertFalse(isUnread(ra), "still unread after opening")
        let after = mailBadge(app)
        print("BADGE before=\(before) after=\(after)")
        if before > 0 { XCTAssertEqual(after, before - 1) }
        shot("31-read-after-open-badge-\(before)-to-\(after)")

        // item 4: swipe right shows Archive (0.9.0: a full swipe archives at once; a short one, a tap on the button)
        // (item 2: gone at once)
        row(app, b).swipeRight()
        let ask = app.buttons["archiveConfirm"].firstMatch
        if ask.waitForExistence(timeout: 3) {
            shot("32-swipe-right-archive")
            ask.tap()
        }
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: row(app, b))
        waitForExpectations(timeout: 2)
        shot("33-archived-gone-at-once")

        // item 3: select several, unread, then archive
        app.buttons["selectButton"].tap()
        row(app, a).tap(); row(app, c).tap()
        shot("34-multi-select")
        app.buttons["bulkUnread"].tap()
        sleep(1)
        XCTAssertTrue(isUnread(row(app, a)) && isUnread(row(app, c)))
        app.buttons["selectButton"].tap()
        row(app, a).tap(); row(app, c).tap()
        app.buttons["bulkRead"].tap()
        sleep(1)
        XCTAssertFalse(isUnread(row(app, a)) || isUnread(row(app, c)))
        app.buttons["selectButton"].tap()
        row(app, a).tap(); row(app, c).tap()
        app.buttons["bulkArchive"].tap()
        expectation(for: gone, evaluatedWith: row(app, a))
        expectation(for: gone, evaluatedWith: row(app, c))
        waitForExpectations(timeout: 2)
        XCTAssertFalse(app.descendants(matching: .any)["mailNotice"].exists, "a change was refused")
        shot("35-bulk-archived")

        // the Archive folder holds all three; select them and delete (the Trash)
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.buttons["folderMenu"].tap()
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Archive'")).firstMatch.tap()
        } else {
            // the folders column is hidden beside a message: one of the sidebar buttons shows it
            let archive = app.descendants(matching: .any)["folder-Archive"].firstMatch
            let toggles = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'sidebar'")).allElementsBoundByIndex
            for t in toggles.reversed() where !archive.exists {
                if t.isHittable { t.tap(); _ = archive.waitForExistence(timeout: 3) }
            }
            XCTAssertTrue(archive.exists, describe(app))
            archive.tap()
        }
        waitForRows(app, [a, b, c])
        app.buttons["selectButton"].tap()
        for s in [a, b, c] { row(app, s).tap() }
        shot("36a-archive-selected")
        XCTAssertTrue(app.buttons["bulkDelete"].waitForExistence(timeout: 5), describe(app))
        app.buttons["bulkDelete"].tap()
        expectation(for: gone, evaluatedWith: row(app, b))
        waitForExpectations(timeout: 2)
        // and the suite agrees: a refresh does not bring them back
        sleep(3)
        app.descendants(matching: .any)["mailList"].swipeDown()
        sleep(4)
        for s in [a, b, c] { XCTAssertFalse(row(app, s).exists, "\(s) came back after a refresh") }
        XCTAssertFalse(app.descendants(matching: .any)["mailNotice"].exists, "a change was refused")
        shot("36-bulk-deleted-from-archive")
    }

    func test11_appearance() throws {
        var app = launch()
        try requireSignedIn(app)
        tab(app, "Settings")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        shot("40-settings-appearance-system")
        app.terminate()
        for look in ["light", "dark"] {
            app = launch(extra: ["-HearthAppearance", look])
            try requireSignedIn(app)
            tab(app, "Mail")
            sleep(3)
            shot("41-mail-\(look)")
            app.terminate()
        }
        app = launch(extra: ["-HearthAppearance", "system"])
        try requireSignedIn(app)
    }

    func test12_shareNoteAndDrive() throws {
        var app = launch()
        try requireSignedIn(app)
        tab(app, "Notes")
        let firstNote = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'note-'")).firstMatch
        XCTAssertTrue(firstNote.waitForExistence(timeout: 20), describe(app))
        firstNote.tap()
        let share = app.buttons["shareNoteButton"]
        XCTAssertTrue(share.waitForExistence(timeout: 20), describe(app))
        share.tap()
        sleep(3)
        shot("42-note-share-sheet")
        app.terminate()
        app = launch()
        try requireSignedIn(app)
        tab(app, "Drive")
        let file = app.staticTexts["ios-test.pdf"]
        // below the folders each run adds: scrolled to
        _ = app.descendants(matching: .any)["driveList"].waitForExistence(timeout: 20)
        for _ in 0..<8 where !(file.exists && file.isHittable) { app.descendants(matching: .any)["driveList"].firstMatch.swipeUp(); sleep(1) }
        XCTAssertTrue(file.waitForExistence(timeout: 20), describe(app))
        file.press(forDuration: 1.2)
        let link = app.buttons["shareLinkButton"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), describe(app))
        link.tap()
        sleep(4)
        shot("43-drive-share-link-sheet")
    }

    func test13_searchTab() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Search")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), describe(app))
        field.tap(); field.typeText("iOS\n")
        let hit = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'searchHit-'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 30), describe(app))
        sleep(1)
        shot("44-search-tab")
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'searchHit-iOS note'")).firstMatch
        if note.exists {
            note.tap()
            XCTAssertTrue(app.staticTexts["noteTitle"].waitForExistence(timeout: 20))
            shot("45-search-opened-note")
        }
    }

    func test14_noteEditorAboveKeyboard() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Notes")
        let new = app.buttons["newNoteButton"]
        XCTAssertTrue(new.waitForExistence(timeout: 20))
        new.tap()
        let t = app.textFields["noteTitleField"]; XCTAssertTrue(t.waitForExistence(timeout: 10))
        t.tap(); t.typeText("Keyboard \(stamp)")
        let b = app.textViews["noteBodyEditor"]; b.tap()
        b.typeText((1...30).map { "line \($0)" }.joined(separator: "\n") + "\nTHE LAST LINE")
        sleep(1)
        shot("46-note-editor-keyboard")
        let kb = app.keyboards.firstMatch
        if kb.exists {
            print("EDITOR body.maxY=\(b.frame.maxY) keyboard.minY=\(kb.frame.minY)")
            XCTAssertLessThanOrEqual(b.frame.maxY, kb.frame.minY + 1, "the text runs under the keyboard")
        } else {
            print("EDITOR no software keyboard shown")
        }
        let last = app.staticTexts["THE LAST LINE"]
        _ = last
        app.buttons["Cancel"].tap()
    }

    // MARK: 0.3.0: several attached accounts

    func accountMenu(_ app: XCUIApplication) -> XCUIElement { app.buttons["accountMenu"].firstMatch }

    /// A row of the open account menu, by the account's label.
    func menuRow(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        let byId = app.buttons["account-\(label)"].firstMatch
        if byId.exists { return byId }
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    /// The red number beside the menu (0 when hidden).
    func othersUnread(_ app: XCUIApplication) -> Int {
        let e = app.descendants(matching: .any)["othersUnread"].firstMatch
        if e.exists { return Int(e.label.filter(\.isNumber)) ?? 0 }
        return Int((accountMenu(app).value as? String ?? "").filter(\.isNumber)) ?? 0
    }

    /// Two made-up accounts (example.net with 3 unread, example.org with 5), offline: the header, the menu, the
    /// switch, the red number, Modify Hearth Domains and a detach. Runs with no suite (CI).
    func test15_accountsOffline() throws {
        let app = launch(reset: true, offline: true, extra: ["-HearthDemoAccounts"])
        let menu = accountMenu(app)
        XCTAssertTrue(menu.waitForExistence(timeout: 30), describe(app))
        XCTAssertTrue(menu.label.contains("example.net"), menu.label)
        // the other account's unread, in red; the tab badge is the active account's
        sleep(2)
        shot("50-accounts-header")
        XCTAssertEqual(othersUnread(app), 5, describe(app))
        // the iPad's top tab bar, and iOS 26's on the CI runner, do not tell the test the badge (screenshots show it)
        if UIDevice.current.userInterfaceIdiom == .phone, case let b = mailBadge(app), b != 0 { XCTAssertEqual(b, 3) }
        menu.tap()
        let second = menuRow(app, "bob@example.org")
        XCTAssertTrue(second.waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(app.buttons["modifyDomains"].exists || app.buttons["Modify Hearth Domains"].exists, describe(app))
        sleep(1)
        shot("51-accounts-menu")
        print("MENU-ROWS \(app.buttons.allElementsBoundByIndex.filter { $0.label.contains("@") || $0.label.contains("Modify") }.map(\.label))")
        second.tap()
        // switched: the header, the list and both numbers follow
        XCTAssertTrue(row(app, "Welcome to the suite").waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(accountMenu(app).label.contains("example.org"), accountMenu(app).label)
        XCTAssertEqual(othersUnread(app), 3)
        if UIDevice.current.userInterfaceIdiom == .phone, case let b = mailBadge(app), b != 0 { XCTAssertEqual(b, 5) }
        sleep(3)
        print("SWITCHED buttons=\(app.navigationBars.buttons.allElementsBoundByIndex.map(\.label))")
        shot("52-accounts-switched")
        // Drive, Notes and Search follow too (they are built afresh); back to Mail
        tab(app, "Settings")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'example.org' OR value CONTAINS 'example.org'")).firstMatch.waitForExistence(timeout: 10), describe(app))
        tab(app, "Mail")
        // Modify Hearth Domains: both listed; detach the one on screen
        accountMenu(app).tap()
        let modify = app.buttons["modifyDomains"].exists ? app.buttons["modifyDomains"] : app.buttons["Modify Hearth Domains"]
        XCTAssertTrue(modify.waitForExistence(timeout: 5))
        modify.tap()
        XCTAssertTrue(app.textFields["attachDomainField"].waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(app.buttons["detach-bob@example.org"].exists, describe(app))
        sleep(1)
        shot("53-modify-domains")
        app.buttons["detach-bob@example.org"].tap()
        let confirm = app.buttons["confirmDetach"].exists ? app.buttons["confirmDetach"].firstMatch : app.buttons.matching(NSPredicate(format: "label == 'Detach'")).element(boundBy: app.buttons.matching(NSPredicate(format: "label == 'Detach'")).count - 1)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), describe(app))
        confirm.tap()
        sleep(1)
        XCTAssertFalse(app.buttons["detach-bob@example.org"].exists, describe(app))
        shot("54-after-detach")
        app.buttons["modifyDone"].tap()
        // one account left: on screen, no red number, the menu still there
        XCTAssertTrue(row(app, "Quarterly numbers").waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(accountMenu(app).label.contains("example.net"))
        XCTAssertEqual(othersUnread(app), 0)
        // the detached account stays gone after a restart
        app.terminate()
        let again = launch(offline: true)
        XCTAssertTrue(accountMenu(again).waitForExistence(timeout: 30))
        accountMenu(again).tap()
        XCTAssertTrue(app.buttons["modifyDomains"].waitForExistence(timeout: 5) || app.buttons["Modify Hearth Domains"].exists)
        XCTAssertFalse(menuRow(again, "bob@example.org").exists, describe(again))
        shot("55-one-account-menu")
    }

    // MARK: 0.4.0: the invite box and Chat

    /// The placeholder of the invite field (a text field's placeholder, never its value).
    func invitePlaceholder(_ app: XCUIApplication) -> String {
        app.textFields["inviteField"].firstMatch.placeholderValue ?? ""
    }

    /// Clears the invite field (its value is an address the test typed, never a secret).
    /// Taps until the field has the keyboard (a hosted runner's first tap sometimes lands before the field takes it).
    func focusInvite(_ field: XCUIElement, at dx: CGFloat = 0.5) {
        for _ in 0..<5 {
            field.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if field.value(forKey: "hasKeyboardFocus") as? Bool ?? false { return }
                usleep(200_000)
            }
        }
        XCTFail("the invite field never took the keyboard")
    }

    func clearInvite(_ field: XCUIElement) {
        // the cursor to the end first (a tap lands where it lands)
        focusInvite(field, at: 0.9)
        let n = (field.value as? String)?.count ?? 0
        if n > 0 { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n + 2)) }
    }

    /// The invite box on two made-up accounts with a mocked suite (`-HearthDemoInvites`): example.net may invite (2
    /// left), example.org is frozen ("Invites open in 12 days"). Under INBOX: a refusal in the suite's words, a send
    /// and the count going down; beside Drive's title: the folded control and its popover; the frozen box grey; Chat's
    /// page. Runs with no suite (CI).
    func test18_inviteBoxAndChatOffline() throws {
        let app = launch(reset: true, offline: true, extra: ["-HearthDemoAccounts", "-HearthDemoInvites"])
        let field = app.textFields["inviteField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), describe(app))
        XCTAssertEqual(invitePlaceholder(app), "You have 2 invites left")
        XCTAssertTrue(field.isEnabled)
        XCTAssertFalse(app.buttons["inviteButton"].isEnabled, "Invite with no address")
        sleep(1)
        shot("70-inbox-invite-box")
        // refused: in the suite's words
        focusInvite(field); field.typeText("taken@example.com")
        XCTAssertTrue(app.buttons["inviteButton"].isEnabled)
        app.buttons["inviteButton"].tap()
        let msg = app.descendants(matching: .any)["inviteMessage"].firstMatch
        XCTAssertTrue(msg.waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(msg.label.contains("invited taken@example.com"), msg.label)
        XCTAssertEqual(invitePlaceholder(app), "You have 2 invites left")
        shot("71-inbox-invite-refused")
        // sent: the count goes down
        clearInvite(field)
        field.typeText("friend@example.com")
        app.buttons["inviteButton"].tap()
        let sent = NSPredicate(format: "label CONTAINS 'Invite sent to friend@example.com'")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "inviteMessage").matching(sent).firstMatch.waitForExistence(timeout: 10), describe(app))
        let one = NSPredicate(format: "placeholderValue == 'You have 1 invite left'")
        expectation(for: one, evaluatedWith: field); waitForExpectations(timeout: 10)
        sleep(1)
        shot("72-inbox-invite-sent")
        // Drive: the folded box beside the title, the field in a popover
        tab(app, "Drive")
        let control = app.buttons["inviteTitleButton"].firstMatch
        if !control.waitForExistence(timeout: 10) { shot("fail-73-drive") }
        XCTAssertTrue(control.exists, describe(app))
        XCTAssertEqual(control.label, "You have 1 invite left")
        sleep(1)
        shot("73-drive-title-invite")
        control.tap()
        XCTAssertTrue(app.textFields["inviteField"].firstMatch.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(invitePlaceholder(app), "You have 1 invite left")
        sleep(1)
        shot("74-drive-invite-popover")
        // away from the popover
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        sleep(1)
        // Notes, Search and Settings carry the control too
        for name in ["Notes", "Search", "Settings"] {
            tab(app, name)
            // on that screen indeed (its bar), not the last one's control
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10), "\(name)\n\(describe(app))")
            if !app.buttons["inviteTitleButton"].firstMatch.waitForExistence(timeout: 10) { shot("fail-75-\(name)") }
            XCTAssertTrue(app.buttons["inviteTitleButton"].firstMatch.exists, "\(name)\n\(describe(app))")
        }
        shot("75-settings-title-invite")
        // Chat: one line
        tab(app, "Chat")
        let coming = app.staticTexts["chatComing"]
        XCTAssertTrue(coming.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(coming.label, "Coming end of Q1 2027 or before")
        XCTAssertTrue(app.buttons["inviteTitleButton"].firstMatch.exists)
        sleep(1)
        shot("76-chat")
        // the other account (example.org): frozen, grey, the reason in words
        tab(app, "Mail")
        accountMenu(app).tap()
        let second = menuRow(app, "bob@example.org")
        XCTAssertTrue(second.waitForExistence(timeout: 10), describe(app))
        second.tap()
        let frozen = NSPredicate(format: "placeholderValue == 'Invites open in 12 days'")
        let f2 = app.textFields["inviteField"].firstMatch
        XCTAssertTrue(f2.waitForExistence(timeout: 10), describe(app))
        expectation(for: frozen, evaluatedWith: f2); waitForExpectations(timeout: 10)
        XCTAssertFalse(f2.isEnabled)
        XCTAssertFalse(app.buttons["inviteButton"].isEnabled)
        sleep(1)
        shot("77-inbox-invites-frozen")
        tab(app, "Drive")
        let c2 = app.buttons["inviteTitleButton"].firstMatch
        XCTAssertTrue(c2.waitForExistence(timeout: 10))
        XCTAssertEqual(c2.label, "Invites open in 12 days")
        c2.tap()
        let reason = app.staticTexts["inviteReason"].firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(reason.label, "Invites open in 12 days.")
        sleep(1)
        shot("78-drive-invites-frozen-popover")
    }

    /// The invite box against the live suite, as the signed-in account: the words the suite gives (a new account's box
    /// is frozen for its first 14 days), under INBOX and beside Drive's title. An invite goes out only when the box is
    /// open and `HEARTH_INVITE_TO` names the one address allowed for live tests; otherwise nothing is sent.
    func test19_inviteBoxLive() throws {
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        let field = app.textFields["inviteField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), describe(app))
        let words = invitePlaceholder(app)
        print("INVITE-PROOF inbox-words=\(words) enabled=\(field.isEnabled) button=\(app.buttons["inviteButton"].isEnabled)")
        XCTAssertTrue(words.hasPrefix("You have ") || words == "Invites: unlimited" || words.hasPrefix("Invites open in ") || words.hasPrefix("Next invite in ") || words == "No invites left" || words == "Invites are paused", words)
        let open = words.hasPrefix("You have ") || words == "Invites: unlimited"
        XCTAssertFalse(words.contains("999"), words)
        if !open { XCTAssertFalse(field.isEnabled) }
        sleep(1)
        shot("80-live-inbox-invite-box")
        tab(app, "Drive")
        let control = app.buttons["inviteTitleButton"].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 15), describe(app))
        let driveLabel = control.label
        XCTAssertEqual(driveLabel, words)
        control.tap()
        sleep(1)
        shot("81-live-drive-invite-popover")
        print("INVITE-PROOF drive-label=\(driveLabel) reason=\(app.staticTexts["inviteReason"].firstMatch.exists ? app.staticTexts["inviteReason"].firstMatch.label : "-")")
        guard words.hasPrefix("You have "), let to = env["HEARTH_INVITE_TO"], to == "jeff20170316@gmail.com" else {
            print("INVITE-PROOF no live send (box \(words.hasPrefix("You have ") ? "open" : "frozen"))")
            return
        }
        let f = app.textFields["inviteField"].firstMatch
        f.tap(); f.typeText(to)
        app.buttons["inviteButton"].tap()
        let msg = app.descendants(matching: .any)["inviteMessage"].firstMatch
        XCTAssertTrue(msg.waitForExistence(timeout: 20), describe(app))
        print("INVITE-PROOF sent message=\(msg.label) now=\(invitePlaceholder(app))")
        shot("82-live-invite-sent")
    }

    // MARK: reply-from (0.5.0)

    /// The compose's From: its value is the address (the label says "From <address>").
    func fromValue(_ app: XCUIApplication) -> String {
        let f = fromControl(app)
        XCTAssertTrue(f.waitForExistence(timeout: 10), describe(app))
        return f.value as? String ?? ""
    }

    func fromControl(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any).matching(identifier: "composeFrom").firstMatch }

    func waitFrom(_ app: XCUIApplication, _ address: String, timeout: TimeInterval = 15) {
        let f = fromControl(app)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if f.exists, (f.value as? String) == address { return }; usleep(300_000) }
        shot("fail-from-\(address)")
        XCTFail("From is \(f.exists ? (f.value as? String ?? "nil") : "not shown") (label \(f.exists ? f.label : "-")), not \(address)\n\(describe(app))")
    }

    /// The picker: "Use another address" with a typed one.
    func useOther(_ app: XCUIApplication, _ address: String) -> String {
        fromControl(app).tap()
        let field = app.textFields["fromOtherField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), describe(app))
        field.tap(); field.typeText(address)
        let note = app.staticTexts["fromOtherNote"].firstMatch
        let said = note.waitForExistence(timeout: 5) ? note.label : "-"
        app.buttons["fromOtherUse"].firstMatch.tap()
        // an iPad with the keyboard up can take the first tap for the field: once more while the picker stays
        for _ in 0..<2 where !waitGone(field, timeout: 3) && app.buttons["fromOtherUse"].firstMatch.exists { app.buttons["fromOtherUse"].firstMatch.tap() }
        waitFrom(app, address)
        sleep(1)   // the picker's sheet closing takes a tap with it
        return said
    }

    func pickRow(_ app: XCUIApplication, _ address: String, shot name: String? = nil) {
        fromControl(app).tap()
        let r = app.buttons["fromRow-\(address.lowercased())"].firstMatch
        XCTAssertTrue(r.waitForExistence(timeout: 10), describe(app))
        if let name { sleep(1); shot(name) }
        r.tap()
        waitFrom(app, address)
        sleep(1)
    }

    /// The suite's refusal, as it said it, anywhere on the compose.
    func refusal(_ app: XCUIApplication, containing s: String, timeout: TimeInterval = 30) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }

    /// The reply-from on a made-up account with a mocked suite (`-HearthDemoInvites`): a reply defaults to the masked
    /// address the message came to (as written, case kept), the picker searches 43 addresses, a listed one and a
    /// typed one at the own domain are taken, a typed foreign one is refused by the suite in its words, a new message
    /// is from the account's own address.
    func test20_replyFromOffline() throws {
        let app = launch(reset: true, offline: true, extra: ["-HearthDemoAccounts", "-HearthDemoInvites"])
        let r = row(app, "Quarterly numbers")
        XCTAssertTrue(r.waitForExistence(timeout: 30), describe(app))
        r.tap()
        let reply = app.buttons["replyButton"]
        XCTAssertTrue(reply.waitForExistence(timeout: 15), describe(app))
        reply.tap()
        waitFrom(app, "Shop-7F3@annabelle.longname.example.net")
        sleep(1)
        shot("90-reply-from-masked")
        // the picker: searchable (43 addresses), a listed alias
        fromControl(app).tap()
        XCTAssertTrue(app.buttons["fromRow-annabelle.longname@example.net"].firstMatch.waitForExistence(timeout: w(10)), describe(app))
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: w(5)), "no search field for 43 addresses\n\(describe(app))")
        sleep(1)
        shot("91-from-picker")
        search.tap(); search.typeText("alias07")
        let a7 = app.buttons["fromRow-alias07@example.net"].firstMatch
        XCTAssertTrue(a7.waitForExistence(timeout: w(5)), describe(app))
        XCTAssertFalse(app.buttons["fromRow-alias08@example.net"].exists)
        sleep(1)
        shot("92-from-picker-search")
        a7.tap()
        waitFrom(app, "alias07@example.net")
        // typed at the own domain
        let note = useOther(app, "made-up-1@annabelle.longname.example.net")
        XCTAssertEqual(note, "One of your addresses.")
        // typed foreign: the app lets it go, the suite refuses in its words
        let note2 = useOther(app, "x@example.info")
        XCTAssertEqual(note2, "Not in your list: the suite may refuse it when you send.")
        app.buttons["sendButton"].tap()
        let refused = refusal(app, containing: "'x@example.info' is not one of your addresses: you may send only from")
        if !refused.waitForExistence(timeout: 15) { shot("fail-93") }
        XCTAssertTrue(refused.exists, "send enabled=\(app.buttons["sendButton"].isEnabled)\n\(describe(app))")
        sleep(1)
        shot("93-from-refused")
        // back to a listed one: it goes
        pickRow(app, "annabelle.longname@example.net")
        app.buttons["sendButton"].tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: fromControl(app)); waitForExpectations(timeout: 20)
        sleep(1)
        // reply all: from the masked address too; the sender and the other recipient, never the account itself
        app.buttons["messageMore"].firstMatch.tap()
        let all = app.buttons["replyAllButton"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10), describe(app))
        all.tap()
        waitFrom(app, "Shop-7F3@annabelle.longname.example.net")
        let to = app.textFields["toField"].firstMatch.value as? String ?? ""
        XCTAssertEqual(to, "sender1@example.net, other@elsewhere.example")
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        // a new message: the account's own address
        backToList(app)
        let write = app.buttons["composeButton"]
        XCTAssertTrue(write.waitForExistence(timeout: 10), describe(app))
        write.tap()
        waitFrom(app, "annabelle.longname@example.net")
        app.buttons["Cancel"].tap()
    }

    /// Live, against mail sent from outside (offsite's mutt, as the test Gmail address) to a masked address of the
    /// account (`RF masked <stamp>` to replytest-<stamp>@<local>.<bd>) and to an alias of it (`RF alias <stamp>` to
    /// `HEARTH_RF_ALIAS`): Reply's From is exactly that address; the picker takes another listed alias
    /// (`HEARTH_RF_ALIAS2`) and a typed address at the own domain; a typed foreign one is refused in the suite's
    /// sentence. Sends only with `HEARTH_RF_SEND=1`, and then only replies to the address the mails came from.
    func test21_replyFromLive() throws {
        guard let user, let s = env["HEARTH_RF_STAMP"], !s.isEmpty, let alias = env["HEARTH_RF_ALIAS"], let alias2 = env["HEARTH_RF_ALIAS2"],
              !alias.isEmpty, !alias2.isEmpty else { throw XCTSkip("no reply-from mails named") }
        let send = env["HEARTH_RF_SEND"] == "1"
        let local = String(user.split(separator: "@")[0]), bd = String(user.split(separator: "@")[1])
        let masked = "replytest-\(s)@\(local).\(bd)"
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        waitForRows(app, ["RF masked \(s)", "RF alias \(s)"])
        // (1) masked: Reply's From is the address it came to
        row(app, "RF masked \(s)").tap()
        XCTAssertTrue(app.buttons["replyButton"].waitForExistence(timeout: 20), describe(app))
        app.buttons["replyButton"].tap()
        waitFrom(app, masked)
        print("RF-PROOF masked reply-from=\(fromValue(app)) to=\(app.textFields["toField"].value as? String ?? "")")
        sleep(1)
        shot("94-live-reply-masked")
        // (2b) a typed one at the own domain, then (3) sent
        let typed = "typed-\(s)@\(local).\(bd)"
        print("RF-PROOF typed note=\(useOther(app, typed)) from=\(fromValue(app))")
        shot("95-live-typed")
        if send {
            app.buttons["sendButton"].tap()
            let gone = NSPredicate(format: "exists == false")
            expectation(for: gone, evaluatedWith: fromControl(app)); waitForExpectations(timeout: 60)
            print("RF-PROOF sent from=\(typed)")
        } else { app.buttons["Cancel"].tap() }
        backToList(app)
        sleep(1)
        // (1) alias: Reply's From is the alias
        row(app, "RF alias \(s)").tap()
        XCTAssertTrue(app.buttons["replyButton"].waitForExistence(timeout: 20), describe(app))
        app.buttons["replyButton"].tap()
        waitFrom(app, alias)
        print("RF-PROOF alias reply-from=\(fromValue(app))")
        sleep(1)
        shot("96-live-reply-alias")
        // (4) a foreign one typed: the suite's sentence (nothing goes out)
        _ = useOther(app, "nobody-\(s)@example.info")
        app.buttons["sendButton"].tap()
        let refused = refusal(app, containing: "is not one of your addresses")
        XCTAssertTrue(refused.waitForExistence(timeout: 30), describe(app))
        print("RF-PROOF refusal=\(refused.label)")
        sleep(1)
        shot("97-live-refused")
        // (2a) another listed alias from the picker, then (3) sent
        pickRow(app, alias2, shot: "98-live-picker")
        print("RF-PROOF picked from=\(fromValue(app))")
        if send {
            app.buttons["sendButton"].tap()
            let gone = NSPredicate(format: "exists == false")
            expectation(for: gone, evaluatedWith: fromControl(app)); waitForExpectations(timeout: 60)
            print("RF-PROOF sent from=\(alias2)")
        } else { app.buttons["Cancel"].tap() }
    }

    var domain2: String? { env["HEARTH_DOMAIN2"].flatMap { $0.isEmpty ? nil : $0 } }
    var user2: String? { env["HEARTH_USER2"].flatMap { $0.isEmpty ? nil : $0 } }
    var password2: String? {
        guard let p = env["HEARTH_PASS_FILE2"], let s = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A second suite attached beside the first (signed in by test01), from the menu's Modify Hearth Domains: the
    /// same sign-in, then both in the menu, each with its count; a switch shows the other's inbox (headers only).
    func test16_attachSecondDomain() throws {
        guard let user, let domain2, let user2, let password2 else { throw XCTSkip("no second suite configured") }
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        let menu = accountMenu(app)
        XCTAssertTrue(menu.waitForExistence(timeout: 20), describe(app))
        menu.tap()
        let modify = app.buttons["modifyDomains"].exists ? app.buttons["modifyDomains"] : app.buttons["Modify Hearth Domains"]
        XCTAssertTrue(modify.waitForExistence(timeout: 5))
        modify.tap()
        let d = app.textFields["attachDomainField"]; XCTAssertTrue(d.waitForExistence(timeout: 10))
        d.tap(); d.typeText(domain2)
        let e = app.textFields["attachEmailField"]; e.tap(); e.typeText(user2)
        shot("56-attach-form")
        app.buttons["attachButton"].tap()
        let list = app.descendants(matching: .any)["mailList"]
        // the sheet closes once attached; the new account is on screen
        // the new account by its address (the first may be on the same suite)
        let who2 = "\(user2.split(separator: "@")[0])@\(domain2)"
        let attached = NSPredicate(format: "label CONTAINS %@", who2)
        webSignIn(app, user: user2, password: password2, retryButton: "attachButton", until: app.buttons.matching(identifier: "accountMenu").matching(attached).firstMatch)
        XCTAssertTrue(accountMenu(app).waitForExistence(timeout: 30), describe(app))
        XCTAssertTrue(accountMenu(app).label.contains(who2), accountMenu(app).label)
        XCTAssertTrue(list.waitForExistence(timeout: 20))
        sleep(4)
        shot("57-second-domain-inbox")
        accountMenu(app).tap()
        let first = menuRow(app, String(user.split(separator: "@")[0]))
        XCTAssertTrue(first.waitForExistence(timeout: 10), describe(app))
        sleep(1)
        shot("58-menu-two-live-accounts")
        print("MENU-ROWS \(app.buttons.allElementsBoundByIndex.filter { $0.label.contains("@") }.map(\.label))")
        first.tap()
        sleep(3)
        XCTAssertFalse(accountMenu(app).label.contains(who2), accountMenu(app).label)
        shot("59-switched-back")
    }

    /// The second suite detached again: gone from the menu and from Modify; the first stays signed in.
    func test17_detachSecondDomain() throws {
        guard let domain2, let user2 else { throw XCTSkip("no second suite configured") }
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Mail")
        XCTAssertTrue(accountMenu(app).waitForExistence(timeout: 20))
        accountMenu(app).tap()
        let modify = app.buttons["modifyDomains"].exists ? app.buttons["modifyDomains"] : app.buttons["Modify Hearth Domains"]
        XCTAssertTrue(modify.waitForExistence(timeout: 5))
        modify.tap()
        let label = "\(user2.split(separator: "@")[0])@\(domain2)"
        let detach = app.buttons["detach-\(label)"]
        XCTAssertTrue(detach.waitForExistence(timeout: 10), describe(app))
        shot("60-modify-two-live")
        detach.tap()
        let confirm = app.buttons["confirmDetach"].exists ? app.buttons["confirmDetach"].firstMatch : app.buttons.matching(NSPredicate(format: "label == 'Detach'")).element(boundBy: app.buttons.matching(NSPredicate(format: "label == 'Detach'")).count - 1)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        sleep(3)
        XCTAssertFalse(app.buttons["detach-\(label)"].exists, describe(app))
        app.buttons["modifyDone"].tap()
        XCTAssertFalse(accountMenu(app).label.contains(label))
        shot("61-after-live-detach")
    }
}
