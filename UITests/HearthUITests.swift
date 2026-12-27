import XCTest

/// Runs against a real suite: the base domain, the address and a file holding the password come from the
/// environment (`TEST_RUNNER_HEARTH_DOMAIN`, `TEST_RUNNER_HEARTH_USER`, `TEST_RUNNER_HEARTH_PASS_FILE` on the
/// xcodebuild line). Without them the live tests skip and only the offline ones run. The password is typed into the
/// suite's own page and never logged; nothing here prints a text field's value.
@MainActor
final class HearthUITests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var domain: String? { env["HEARTH_DOMAIN"] }
    var user: String? { env["HEARTH_USER"] }
    var password: String? {
        guard let p = env["HEARTH_PASS_FILE"], let s = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var stamp: String { env["HEARTH_STAMP"] ?? String(Int(Date().timeIntervalSince1970)) }

    override func setUp() async throws { continueAfterFailure = false }

    func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        if let dir = env["HEARTH_SHOTS_DIR"] {
            let idiom = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(idiom)-\(name).png"))
        }
    }

    func launch(reset: Bool = false, lock: Bool = false, offline: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = (reset ? ["-HearthResetState"] : []) + ["-HearthLock", lock ? "on" : "off"] + (offline ? ["-HearthSimulateOffline"] : [])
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
        waitForExpectations(timeout: 10)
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

        // the system's consent sheet: "<App> Wants to Use <login> to Sign In"
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let cont = springboard.buttons["Continue"]
        if cont.waitForExistence(timeout: 20) {
            shot("03-system-consent-sheet")
            cont.tap()
        }

        // the suite's pages in the web sheet: the sign-in page (unless Safari's cookie still has a session), then
        // the consent page "Allow <App>?" (unless this app was allowed before); then back in the app
        let safari = XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")
        let mailList = app.descendants(matching: .any)["mailList"]
        var signedIn = false, allowed = false
        let deadline = Date().addingTimeInterval(120)
        while !mailList.exists && Date() < deadline {
            for host in [app, safari] {
                let pass = host.secureTextFields.firstMatch
                let allow = host.webViews.buttons["Allow"].firstMatch
                if !signedIn && pass.exists {
                    _ = host.webViews.buttons["Sign in"].firstMatch.waitForExistence(timeout: 20)
                    sleep(2)
                    shot("04-login-page")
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
                } else if !allowed && allow.exists {
                    sleep(1)
                    shot("05-suite-consent-page")
                    allow.tap()
                    allowed = true
                    sleep(2)
                }
            }
            sleep(1)
        }

        // back in the app, in the lists
        if !mailList.waitForExistence(timeout: 20) { shot("fail-after-sign-in") }
        XCTAssertTrue(mailList.exists, "not in the lists after sign-in\n\(describe(app))")
        sleep(2)
        shot("06-home-after-sign-in")
    }

    // MARK: the lists (signed in by test01)

    func requireSignedIn(_ app: XCUIApplication) throws {
        guard domain != nil else { throw XCTSkip("no live suite configured") }
        if !app.tabBars.buttons["Mail"].waitForExistence(timeout: 15) && !app.buttons["Mail"].exists {
            throw XCTSkip("not signed in")
        }
    }

    func tab(_ app: XCUIApplication, _ name: String) {
        let t = app.tabBars.buttons[name]
        if t.exists { t.tap() } else { app.buttons[name].firstMatch.tap() }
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
        let s = app.textFields["subjectField"]; s.tap(); s.typeText(subject)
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
        let s = app.textFields["subjectField"]; s.tap(); s.typeText(subject)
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
        let s = app.textFields["subjectField"]; s.tap(); s.typeText(subject)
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
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        sleep(1)
        shot("19-settings")
        app.swipeUp()
        XCTAssertTrue(app.buttons["signOutButton"].waitForExistence(timeout: 5))
    }
}
