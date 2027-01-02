import XCTest

/// 0.15.0: the Entry Code (phones only, optional, a gate). All offline: the demo accounts, nothing asked of a suite. What
/// the tests drive: the offer once, the four kinds as an even 2 x 2, the three grids of 24 with spoken names, set twice,
/// the gate after a relaunch, wrong tries and the wait (which survives a relaunch), the timeout typed as `2d4h5m`, the
/// time away, the hidden lock on the title, "Forgot it?", turning it off, and the code gone with the last account.
extension HearthUITests {
    static let entryArgs = ["-HearthDemoAccounts", "-HearthSimulateOffline", "-HearthEntryOffer", "on"]

    /// A fresh install with the offer on screen.
    func entryLaunch(extra: [String] = []) -> XCUIApplication {
        let app = launch(reset: true, extra: Self.entryArgs + extra)
        XCTAssertTrue(element(app, "entryOfferTitle").waitForExistence(timeout: w(30)), "the offer\n\(describe(app))")
        return app
    }

    /// Picks the pictures of a grid in order; each tap is checked by the count line (nothing marks a tile).
    func pickPictures(_ app: XCUIApplication, _ prefix: String, _ names: [String]) {
        for (i, n) in names.enumerated() {
            let b = app.buttons["\(prefix)-pic-\(n)"].firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: w(8)), "no picture \(n)\n\(describe(app))")
            for _ in 0..<8 where !b.isHittable { app.swipeUp(); usleep(400_000) }
            let count = element(app, "\(prefix)-count")
            var ok = false
            for _ in 0..<3 where !ok {
                b.tap()
                let end = Date().addingTimeInterval(w(4))
                while Date() < end && !count.label.hasPrefix("\(i + 1) picked") { usleep(200_000) }
                ok = count.label.hasPrefix("\(i + 1) picked")
            }
            XCTAssertTrue(ok, "\(n) was not picked: \(count.label)\n\(describe(app))")
        }
    }

    /// Sets a typed code from the offer (or Settings) through the whole flow, twice.
    func setTextCode(_ app: XCUIApplication, _ code: String, chooseKind: Bool = true) {
        if chooseKind { tapButton(app, "entryKind-text") }
        typeInto(app, "entryNew-text", code, secure: true)
        tapButton(app, "entrySetupNext")
        typeInto(app, "entryConfirm-text", code, secure: true)
        tapButton(app, "entrySetupNext")
    }

    func entryOpen(_ app: XCUIApplication, text code: String) {
        XCTAssertTrue(element(app, "entryGateTitle").waitForExistence(timeout: w(20)), "the code screen\n\(describe(app))")
        sleep(1)                                    // the screen comes in with a fade: a tap during it gives no focus
        shot("entry-gate-before-typing")
        typeInto(app, "entryGate-text", code, secure: true)
        tapButton(app, "entryOpen")
        XCTAssertTrue(waitGone(element(app, "entryGateTitle"), timeout: 20), "the code screen went\n\(describe(app))")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: w(20)) || app.buttons["Mail"].firstMatch.waitForExistence(timeout: w(20)), "the app opened\n\(describe(app))")
    }

    // MARK: the offer, the kinds, the grids

    /// The offer says what it is (optional, this phone, a gate, Face ID does not open the app); the four kinds are an even
    /// 2 x 2 of equal buttons; each of the three grids has 24 tiles, each at least 44 points and with a spoken name; picks
    /// show as dots and a count, never as marked tiles; a code of pictures is set twice and opens the app after a relaunch.
    func test110_entryKindsAndGridsOffline() throws {
        let app = entryLaunch()
        XCTAssertTrue(textShown(app, "It is optional and only for this phone."), describe(app))
        XCTAssertTrue(textShown(app, "Nothing else opens the app, not even Face ID."), describe(app))
        shot("110-offer")
        tapButton(app, "entryOfferSet")
        XCTAssertTrue(element(app, "entrySetupTitle").waitForExistence(timeout: w(10)), describe(app))
        let kinds = ["text", "animals", "cars", "foods"].map { app.buttons["entryKind-\($0)"].firstMatch }
        for k in kinds { XCTAssertTrue(k.waitForExistence(timeout: w(5)), describe(app)) }
        let f = kinds.map(\.frame)
        XCTAssertTrue(f.allSatisfy { abs($0.width - f[0].width) < 2 && abs($0.height - f[0].height) < 2 }, "four equal buttons \(f)")
        XCTAssertEqual(Set(f.map { Int($0.minY) }).count, 2, "two rows \(f)")
        XCTAssertEqual(Set(f.map { Int($0.minX) }).count, 2, "two columns \(f)")
        shot("110-kinds")
        // each grid: 24 named tiles of at least 44 points (the animals are drawn, cars and foods are emoji)
        for (kind, sample) in [("animals", "Water buffalo"), ("cars", "Fire truck"), ("foods", "Ice cream")] {
            tapButton(app, "entryKind-\(kind)")
            let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "entryNew-pic-"))
            XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: w(10)), describe(app))
            XCTAssertEqual(tiles.count, 24, "24 tiles for \(kind)")
            for i in 0..<tiles.count {
                let t = tiles.element(boundBy: i)
                XCTAssertFalse(t.label.isEmpty, "a spoken name for tile \(i)")
                XCTAssertGreaterThanOrEqual(t.frame.width, 44, "\(t.label) is at least 44 points wide"); XCTAssertGreaterThanOrEqual(t.frame.height, 44)
            }
            XCTAssertTrue(app.buttons[sample].firstMatch.exists, "\(sample) is spoken by its name")
            shot("110-grid-\(kind)")
            tapButton(app, "entrySetupKind")
        }
        // a code of cars: picked, shown as a count and dots, confirmed by picking again; repeats are allowed
        tapButton(app, "entryKind-cars")
        let code = ["fire-truck", "fire-truck", "rocket", "bus", "train"]
        pickPictures(app, "entryNew", code)
        XCTAssertFalse(element(app, "entryNew-picks").exists, "the picks are not shown until asked")
        tapSwitch(app, "entryNew-showpicks")
        XCTAssertTrue(waitLabel(element(app, "entryNew-picks"), contains: "Fire truck, Fire truck, Rocket, Bus, Train"), describe(app))
        tapButton(app, "entrySetupNext")
        XCTAssertTrue(waitLabel(element(app, "entrySetupStep"), contains: "once more"), describe(app))
        // a different second entry is refused in the sentence and starts over
        pickPictures(app, "entryConfirm", ["bus", "bus", "bus", "bus"])
        tapButton(app, "entrySetupNext")
        XCTAssertTrue(textShown(app, "Those are not the same. Enter it again."), describe(app))
        // too short is refused too
        pickPictures(app, "entryNew", ["bus", "bus", "bus"])
        tapButton(app, "entrySetupNext")
        XCTAssertTrue(textShown(app, "Pick at least 4 pictures."), describe(app))
        tapButton(app, "entrySetupKind"); tapButton(app, "entryKind-cars")
        pickPictures(app, "entryNew", code)
        tapButton(app, "entrySetupNext")
        pickPictures(app, "entryConfirm", code)
        tapButton(app, "entrySetupNext")
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(20)), "set: the app is open\n\(describe(app))")
        // a new launch: the gate stands in front; a wrong order is refused, the right one opens
        app.terminate()
        let again = launch(extra: ["-HearthDemoAccounts", "-HearthSimulateOffline"])
        XCTAssertTrue(element(again, "entryGateTitle").waitForExistence(timeout: w(20)), "asked after a cold start\n\(describe(again))")
        XCTAssertFalse(element(again, "mailList").isHittable, "nothing of the app is reachable behind the code screen")
        shot("110-gate-cars")
        pickPictures(again, "entryGate", ["rocket", "fire-truck", "fire-truck", "bus", "train"])
        tapButton(again, "entryOpen")
        XCTAssertTrue(textShown(again, "That is not your Entry Code."), describe(again))
        pickPictures(again, "entryGate", code)
        tapButton(again, "entryOpen")
        XCTAssertTrue(waitGone(element(again, "entryGateTitle"), timeout: 20), "the code screen went\n\(describe(again))")
        XCTAssertTrue(element(again, "mailList").isHittable, "the right pictures open the app\n\(describe(again))")
    }

    // MARK: wrong tries

    /// Characters: four to 32. Two wrong tries are free, the third waits 10 minutes (counted down on screen, the right code
    /// refused meanwhile), and the wait survives the app being closed.
    func test111_entryWrongTriesAndTheWaitOffline() throws {
        let app = entryLaunch()
        tapButton(app, "entryOfferSet")
        tapButton(app, "entryKind-text")
        typeInto(app, "entryNew-text", "abc", secure: true)
        tapButton(app, "entrySetupNext")
        XCTAssertTrue(textShown(app, "A code has at least 4 characters."), describe(app))
        // a different confirmation starts over
        let f = element(app, "entryNew-text")
        f.tap(); f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5)); f.typeText("blue-door")
        tapButton(app, "entrySetupNext")
        typeInto(app, "entryConfirm-text", "blue-dooR", secure: true)
        tapButton(app, "entrySetupNext")
        XCTAssertTrue(textShown(app, "Those are not the same. Enter it again."), describe(app))
        setTextCode(app, "blue-door", chooseKind: false)
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(20)), describe(app))
        app.terminate()
        let again = launch(extra: ["-HearthDemoAccounts", "-HearthSimulateOffline"])
        XCTAssertTrue(element(again, "entryGateTitle").waitForExistence(timeout: w(20)), describe(again))
        XCTAssertEqual(element(again, "entryGateTitle").label, "Hearth", "the realm's name, else the app's (the demo suite names none)")
        for tryNo in 1...3 {
            typeInto(again, "entryGate-text", "wrong\(tryNo)", secure: true)
            tapButton(again, "entryOpen")
            XCTAssertTrue(textShown(again, "That is not your Entry Code."), "try \(tryNo)\n\(describe(again))")
            if tryNo < 3 { XCTAssertFalse(element(again, "entryWait").exists, "the first two tries are free") }
        }
        XCTAssertTrue(element(again, "entryWait").waitForExistence(timeout: w(10)), "the wait after the third\n\(describe(again))")
        XCTAssertTrue(element(again, "entryWait").label.hasPrefix("Try again in 9 min") || element(again, "entryWait").label.hasPrefix("Try again in 10 min"), element(again, "entryWait").label)
        shot("111-waiting")
        // the right code is refused while it waits
        typeInto(again, "entryGate-text", "blue-door", secure: true)
        tapButton(again, "entryOpen")
        sleep(2)
        XCTAssertTrue(element(again, "entryGateTitle").exists, "still the code screen: no opening during the wait")
        XCTAssertFalse(element(again, "mailList").isHittable, "no opening during the wait")
        // closed and opened again: still waiting
        again.terminate()
        let third = launch(extra: ["-HearthDemoAccounts", "-HearthSimulateOffline"])
        XCTAssertTrue(element(third, "entryWait").waitForExistence(timeout: w(20)), "the wait survived a relaunch\n\(describe(third))")
    }

    // MARK: the timeout, the hidden lock, Settings

    /// Settings: Entry Code On, the timeout typed as 2d4h5m and refused above the maximum, asked again after a minute away,
    /// the hidden lock (a long press on the title) and turning it off (asks for the code first).
    func test112_entryTimeoutHiddenLockAndSettingsOffline() throws {
        let app = entryLaunch()
        tapButton(app, "entryOfferSet")
        setTextCode(app, "open sesame")
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(20)), describe(app))
        tab(app, "Settings")
        let row = app.buttons["entryCodeRow"].firstMatch
        for _ in 0..<6 where !row.exists { app.swipeUp(); sleep(1) }
        XCTAssertTrue(row.label.contains("On"), row.label)
        row.tap()
        XCTAssertTrue(element(app, "entryToggle").waitForExistence(timeout: w(10)), describe(app))
        XCTAssertEqual(element(app, "entryTimeoutValue").label, "Asked again after, 15 min", "the realm's default, 15 minutes")
        XCTAssertTrue(textShown(app, "press and hold the top of the screen"), describe(app))
        typeInto(app, "entryTimeoutField", "2d4h5m")
        tapButton(app, "entryTimeoutSave")
        XCTAssertTrue(textShown(app, "The app asks again after 2 days 4 h 5 min."), describe(app))
        typeInto(app, "entryTimeoutField", "5w")
        tapButton(app, "entryTimeoutSave")
        XCTAssertTrue(textShown(app, "That is too long. The most is 4 weeks."), describe(app))
        // the refused text stays in the box: clear it, then the new one
        let box = element(app, "entryTimeoutField")
        box.tap()
        box.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        box.typeText("1")
        tapButton(app, "entryTimeoutSave")
        XCTAssertTrue(textShown(app, "The app asks again after 1 min."), describe(app))
        shot("112-settings")
        goBack(app)
        // a few seconds away: not asked
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        XCTAssertFalse(element(app, "entryGateTitle").waitForExistence(timeout: w(3)), "not asked after a few seconds\n\(describe(app))")
        // the hidden lock: a long press on the name at the top
        // (on whatever screen the app is: the press works on every one)
        // the middle of the bar, under the status bar (a 390 x 844 phone: y 80), where the title is
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 80)).press(forDuration: 1.3)
        XCTAssertTrue(element(app, "entryGateTitle").waitForExistence(timeout: w(10)), "the hidden lock\n\(describe(app))")
        // a menu the press may have opened (the account switcher's) stays under the code screen: covered, never reachable
        XCTAssertFalse(app.buttons["Modify Hearth Domains"].isHittable, "no menu of the app can be touched through the code screen")
        XCTAssertFalse(element(app, "entryToggle").isHittable || element(app, "entryCodeRow").isHittable)
        entryOpen(app, text: "open sesame")
        // more than a minute away: asked again
        XCUIDevice.shared.press(.home)
        sleep(67)
        app.activate()
        XCTAssertTrue(element(app, "entryGateTitle").waitForExistence(timeout: w(15)), "asked again after the timeout\n\(describe(app))")
        entryOpen(app, text: "open sesame")
        // turn it off: the code is asked first
        tab(app, "Settings")
        for _ in 0..<6 where !app.buttons["entryCodeRow"].exists { app.swipeUp(); sleep(1) }
        app.buttons["entryCodeRow"].firstMatch.tap()
        let toggle = app.switches["entryToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: w(10)), describe(app))
        XCTAssertEqual(toggle.value as? String, "1", "the code is on")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(element(app, "entryAskTitle").waitForExistence(timeout: w(10)), "asks for the code before turning it off\n\(describe(app))")
        typeInto(app, "entryAsk-text", "not it", secure: true)
        tapButton(app, "entryAskGo")
        XCTAssertTrue(textShown(app, "That is not your Entry Code."), describe(app))
        typeInto(app, "entryAsk-text", "open sesame", secure: true)
        tapButton(app, "entryAskGo")
        XCTAssertTrue(waitGone(element(app, "entryAskTitle")), describe(app))
        goBack(app)
        XCTAssertTrue(app.buttons["entryCodeRow"].firstMatch.label.contains("Off"), app.buttons["entryCodeRow"].firstMatch.label)
        // off: a new launch opens straight in
        app.terminate()
        let again = launch(extra: ["-HearthDemoAccounts", "-HearthSimulateOffline"])
        XCTAssertTrue(element(again, "mailList").waitForExistence(timeout: w(30)), describe(again))
        XCTAssertFalse(element(again, "entryGateTitle").exists)
    }

    // MARK: forgot it, and the last sign-out

    /// "Forgot it?": sign in again (answered at once here), then a new code of any kind; the old one is not asked for any more.
    func test113_entryForgotItOffline() throws {
        let app = entryLaunch(extra: ["-HearthEntryForgotDemo"])
        tapButton(app, "entryOfferSet")
        setTextCode(app, "first code")
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(20)), describe(app))
        app.terminate()
        let again = launch(extra: ["-HearthDemoAccounts", "-HearthSimulateOffline", "-HearthEntryForgotDemo"])
        XCTAssertTrue(element(again, "entryGateTitle").waitForExistence(timeout: w(20)), describe(again))
        tapButton(again, "entryForgot")
        let go = again.buttons["Sign in again"].firstMatch
        XCTAssertTrue(go.waitForExistence(timeout: w(5)), describe(again))
        XCTAssertTrue(shownCI(again, "Nothing is lost.", timeout: 3), describe(again))
        go.tap()
        XCTAssertTrue(waitLabel(element(again, "entrySetupTitle"), contains: "Choose a new Entry Code"), "a new code is asked\n\(describe(again))")
        XCTAssertFalse(element(again, "mailList").isHittable, "only the code screen shows until then")
        // a new code of another kind
        tapButton(again, "entryKind-animals")
        let code = ["owl", "frog", "dog", "cat"]
        pickPictures(again, "entryNew", code)
        tapButton(again, "entrySetupNext")
        pickPictures(again, "entryConfirm", code)
        tapButton(again, "entrySetupNext")
        XCTAssertTrue(element(again, "mailList").waitForExistence(timeout: w(20)), "opens\n\(describe(again))")
        again.terminate()
        let third = launch(extra: ["-HearthDemoAccounts", "-HearthSimulateOffline"])
        XCTAssertTrue(element(third, "entryGateTitle").waitForExistence(timeout: w(20)), describe(third))
        pickPictures(third, "entryGate", code)
        tapButton(third, "entryOpen")
        XCTAssertTrue(waitGone(element(third, "entryGateTitle"), timeout: 20), "the new code opens the app\n\(describe(third))")
    }

    /// The code goes with the last account, however it goes: signing out of the first of two leaves it; the last one clears
    /// it, and the next sign-in offers one again.
    func test114_entryCodeClearedWithTheLastAccountOffline() throws {
        let app = entryLaunch()
        tapButton(app, "entryOfferSet")
        setTextCode(app, "blue-door")
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(20)), describe(app))
        func signOutOnce() {
            tab(app, "Settings")
            tapButton(app, "signOutButton")
            confirm(app, "confirmSignOut", "Sign out")
        }
        signOutOnce()
        // the other account's Settings stays on screen; the Mail tab is chosen again until it answers (a tap can land while
        // the screen is still changing accounts)
        for _ in 0..<4 where !element(app, "mailList").exists {
            tab(app, "Mail")
            _ = element(app, "mailList").waitForExistence(timeout: w(8))
        }
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(20)), "one account is left\n\(describe(app))")
        tab(app, "Settings")
        let row = app.buttons["entryCodeRow"].firstMatch
        for _ in 0..<6 where !row.exists { app.swipeUp(); sleep(1) }
        XCTAssertTrue(row.label.contains("On"), "the code stays while an account is left: \(row.label)")
        signOutOnce()
        XCTAssertTrue(app.textFields["domainField"].waitForExistence(timeout: w(20)), "signed out of everything\n\(describe(app))")
        app.terminate()
        // signed in again (the demo accounts): no gate, the offer again
        let again = launch(extra: ["-HearthDemoAccounts", "-HearthSimulateOffline", "-HearthEntryOffer", "on"])
        XCTAssertTrue(element(again, "entryOfferTitle").waitForExistence(timeout: w(30)), "the offer again\n\(describe(again))")
        XCTAssertFalse(element(again, "entryGateTitle").exists, "no code is left")
    }
}
