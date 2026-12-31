import XCTest
import CryptoKit

/// 0.13.0: Hearth Chat. test81-83 run with no realm (CI): the chat relay in memory with two people on it, Bob and Cat,
/// each a real hearth-chat-core device in the app's process (`-HearthDemoChat`, App/Sources/Accounts/DemoChat.swift);
/// the app's own device is the real core with its real encrypted store. test85-89 are the live run on a real realm
/// (`HEARTH_CHAT_*` from the environment; skipped without them): the account signed in by test01, the other side
/// hearth-cli on another machine, driven step by step by the operator's script. Nothing here prints a passcode or a
/// message beyond the test's own made-up words.
extension HearthUITests {
    static let demoChat = ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSuite", "-HearthDemoChat"]

    func chatTab(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(30)), describe(app))
        tab(app, "Chat")
        XCTAssertTrue(element(app, "chatAlpha").waitForExistence(timeout: w(20)), "the alpha notice on the chat screen\n\(describe(app))")
    }

    func tapSwitch(_ app: XCUIApplication, _ id: String) {
        // the number pad covers half of a small phone's screen, and the swipes below would land on it
        let done = app.buttons["keyboardDone"].firstMatch
        if done.exists && done.isHittable { done.tap() }
        let s = app.switches[id].firstMatch
        for _ in 0..<6 where !s.exists || !s.isHittable { app.swipeUp() }
        for _ in 0..<8 where !s.exists || !s.isHittable { app.swipeDown() }
        if !s.waitForExistence(timeout: w(5)) { shot("fail-switch-\(id)") }
        XCTAssertTrue(s.exists, "no switch \(id)\n\(describe(app))")
        if s.value as? String != "1" { s.switches.firstMatch.exists ? s.switches.firstMatch.tap() : s.tap() }
        if s.value as? String != "1" { s.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
    }

    func tapButton(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 10) {
        let b = app.buttons[id].firstMatch
        if !b.exists, app.buttons["keyboardDone"].firstMatch.exists { app.buttons["keyboardDone"].firstMatch.tap() }
        // a row of a form below the screen is not made until it is scrolled to
        if !b.waitForExistence(timeout: w(min(timeout, 3))) { for _ in 0..<6 where !b.exists { app.swipeUp() } }
        if !b.waitForExistence(timeout: w(timeout)) { shot("fail-\(id)") }
        XCTAssertTrue(b.exists, "no button \(id)\n\(describe(app))")
        for _ in 0..<4 where !b.isHittable { app.swipeUp() }
        b.tap()
    }

    func typeInto(_ app: XCUIApplication, _ id: String, _ text: String, secure: Bool = false) {
        let any = element(app, id)
        if !any.waitForExistence(timeout: w(5)) {
            for _ in 0..<3 where !any.exists { app.swipeDown() }
            for _ in 0..<5 where !any.exists { app.swipeUp() }
        }
        if !any.waitForExistence(timeout: w(10)) { shot("fail-field-\(id)") }
        XCTAssertTrue(any.exists, "no field \(id)\n\(describe(app))")
        // a tap scrolls a field into view by itself (a swipe could scroll a form's row away and unmake it)
        any.tap()
        any.typeText(text)
    }

    /// Text on screen holding `s`, case aside (iOS 18 shows a list's section header in capitals).
    func shownCI(_ app: XCUIApplication, _ s: String, timeout: TimeInterval = 10) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", s)).firstMatch.waitForExistence(timeout: w(timeout))
    }

    func pickAnimals(_ app: XCUIApplication, _ prefix: String, _ names: [String]) {
        for n in names {
            let b = app.buttons["\(prefix)-animal-\(n)"].firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: w(5)), "no animal \(n)\n\(describe(app))")
            b.tap()   // a tap scrolls the tile into view (a swipe could scroll the grid's row away)
        }
    }

    /// First use with a PIN (the quickest), every open (or once a day).
    func chatSetUpWithPin(_ app: XCUIApplication, _ pin: String, daily: Bool = false, expectList: Bool = true) {
        XCTAssertTrue(element(app, "chatSetupIntro").waitForExistence(timeout: w(20)), "the first-use screen\n\(describe(app))")
        if element(app, "chatSetupUnknownWhy").exists { print("SETUP-UNKNOWN \(element(app, "chatSetupUnknownWhy").label)") }
        typeInto(app, "setup-pin", pin, secure: true)
        tapButton(app, "chatSetupGo")
        typeInto(app, "confirm-pin", pin, secure: true)
        if daily {
            let picker = element(app, "chatSetupWindow")
            for _ in 0..<4 where !picker.exists || !picker.isHittable { app.swipeUp() }
            picker.tap()
            let day = app.buttons["Once a day"].firstMatch
            XCTAssertTrue(day.waitForExistence(timeout: w(5)), describe(app))
            day.tap()
        }
        tapSwitch(app, "chatSetupAck")
        // the account had chat elsewhere already (a new identity here): its own box to tick
        app.swipeUp()
        if app.switches["chatSetupAckOther"].exists || element(app, "chatSetupAckOther").exists || shownCI(app, "already has chat on another", timeout: 2) {
            tapSwitch(app, "chatSetupAckOther")
        }
        tapButton(app, "chatSetupGo")
        guard expectList else { return }
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "chat open after first use\n\(describe(app))")
    }

    /// Unlocks when the lock shows; answers whether it did (false: chat opened without the passcode, within its window).
    @discardableResult
    func unlockWithPin(_ app: XCUIApplication, _ pin: String, mustAsk: Bool = true) -> Bool {
        let locked = element(app, "chatLocked"), list = element(app, "chatList")
        let end = Date().addingTimeInterval(w(20))
        while Date() < end && !locked.exists && !list.exists { usleep(300_000) }
        if !mustAsk && list.exists && !locked.exists { return false }
        for t in ["Chat asks", "You locked chat"] {
            let why = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", t)).firstMatch
            if why.exists { print("LIVE-CHAT lock screen: \(why.label)") }
        }
        XCTAssertTrue(locked.waitForExistence(timeout: w(15)), "the lock\n\(describe(app))")
        typeInto(app, "unlock-pin", pin, secure: true)
        tapButton(app, "chatUnlock")
        if !element(app, "chatList").waitForExistence(timeout: w(30)) { shot("fail-unlock") }
        XCTAssertTrue(element(app, "chatList").exists, "unlocked\n\(describe(app))")
        return true
    }

    // MARK: offline

    /// First use with the animal grid (7 picks, in order, entered twice), the alpha page, Lock now, a wrong order
    /// refused, the right one, and a relaunch asking again (every open).
    func test81_chatAnimalsAndLockOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        XCTAssertTrue(waitLabel(element(app, "chatAlpha"), contains: "alpha software"))
        tapButton(app, "chatAlphaLink")
        XCTAssertTrue(element(app, "alphaPage").waitForExistence(timeout: w(5)))
        XCTAssertTrue(textShown(app, "What may go wrong"))
        shot("81-alpha-page")
        goBack(app)
        XCTAssertTrue(element(app, "chatSetupIntro").waitForExistence(timeout: w(10)))
        app.buttons["Animals"].firstMatch.tap()
        let seven = ["owl", "frog", "dog", "water-buffalo", "camel-spider", "marmot", "gerbil"]
        pickAnimals(app, "setup", seven)
        XCTAssertTrue(waitLabel(element(app, "setup-animal-count"), contains: "7 picked"))
        XCTAssertTrue(textShown(app, "Strength:"), "the strength line")
        shot("81-animal-grid")
        tapButton(app, "chatSetupGo")
        XCTAssertTrue(element(app, "chatSetupConfirmWords").waitForExistence(timeout: w(5)))
        pickAnimals(app, "confirm", seven)
        tapSwitch(app, "chatSetupAck")
        tapButton(app, "chatSetupGo")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "chat open\n\(describe(app))")
        // Bob's request arrives (the made-up realm's other person)
        XCTAssertTrue(app.buttons["Requests (1)"].waitForExistence(timeout: w(20)), "Bob's message request\n\(describe(app))")
        shot("81-list")
        tapButton(app, "chatLockNow")
        XCTAssertTrue(element(app, "chatLocked").waitForExistence(timeout: w(10)))
        XCTAssertTrue(textShown(app, "You locked chat."))
        pickAnimals(app, "unlock", ["frog", "owl", "dog", "water-buffalo", "camel-spider", "marmot", "gerbil"])
        tapButton(app, "chatUnlock")
        XCTAssertTrue(textShown(app, "That is not the passcode."), "the wrong order is refused\n\(describe(app))")
        pickAnimals(app, "unlock", seven)
        tapButton(app, "chatUnlock")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(20)), "the right order opens\n\(describe(app))")
        // every open (the default): a new launch asks again
        app.terminate()
        let again = launch(extra: Self.demoChat)
        chatTab(again)
        XCTAssertTrue(element(again, "chatLocked").waitForExistence(timeout: w(15)), "asked again after a relaunch\n\(describe(again))")
        shot("81-locked-after-relaunch")
    }

    /// Bob's request accepted, messages both ways, a reply and a reaction, a group of three named, the safety number
    /// and its QR, the verified mark, an unknown address refused in plain words.
    func test82_chatRequestMessagesGroupOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUpWithPin(app, "402917")
        let req = app.buttons["Requests (1)"].firstMatch
        XCTAssertTrue(req.waitForExistence(timeout: w(20)), describe(app))
        req.tap()
        let bob = element(app, "conv-bob@example.net")
        XCTAssertTrue(bob.waitForExistence(timeout: w(10)), describe(app))
        bob.tap()
        XCTAssertTrue(element(app, "requestWords").waitForExistence(timeout: w(10)))
        XCTAssertTrue(textShown(app, "Hello from Bob."), "the request shows what was sent")
        shot("82-request")
        tapButton(app, "requestAccept")
        typeInto(app, "chatComposer", "Hi Bob, from the phone.")
        tapButton(app, "chatSend")
        XCTAssertTrue(textShown(app, "Hi Bob, from the phone."))
        XCTAssertTrue(element(app, "sentMark").waitForExistence(timeout: w(10)), "sent")
        XCTAssertTrue(textShown(app, "Bob got your message.", timeout: 20), "Bob's answer arrived\n\(describe(app))")
        // a reaction to Bob's answer
        let theirs = app.staticTexts.matching(NSPredicate(format: "label == %@", "Bob got your message.")).firstMatch
        theirs.press(forDuration: 1.2)
        let react = app.buttons["React"].firstMatch
        XCTAssertTrue(react.waitForExistence(timeout: w(5)), describe(app))
        react.tap()
        app.buttons["\u{1F44D}"].firstMatch.tap()
        XCTAssertTrue(element(app, "reactions").waitForExistence(timeout: w(10)), "the reaction under the message")
        shot("82-thread")
        goBack(app)
        // a group of three, named
        tapButton(app, "chatNew")
        app.buttons["Group"].firstMatch.tap()
        typeInto(app, "chatNewName", "Lunch crew")
        typeInto(app, "chatNewAddress", "bob@example.net\ncat@example.net")
        tapButton(app, "chatNewGo")
        XCTAssertTrue(textShown(app, "You started a group with bob@example.net, cat@example.net.", timeout: 20), describe(app))
        XCTAssertTrue(textShown(app, "bob@example.net has an old device that was left out."), "Bob's stale device left out, in words\n\(describe(app))")
        XCTAssertTrue(textShown(app, "Hi from Cat.", timeout: 20), "Cat joined and wrote\n\(describe(app))")
        XCTAssertTrue(app.navigationBars["Lunch crew"].waitForExistence(timeout: w(10)), "the group's name")
        shot("82-group")
        tapButton(app, "chatInfo")
        XCTAssertTrue(shownCI(app, "of at most 50"), describe(app))
        tapButton(app, "verify-bob@example.net")
        XCTAssertTrue(element(app, "safetyNumber").waitForExistence(timeout: w(10)))
        XCTAssertTrue(element(app, "safetyQR").exists, "the QR code")
        shot("82-safety-number")
        tapButton(app, "markVerified")
        XCTAssertTrue(element(app, "verifiedMark").waitForExistence(timeout: w(10)))
        goBack(app); goBack(app); goBack(app)
        // nobody there
        tapButton(app, "chatNew")
        typeInto(app, "chatNewAddress", "nobody@example.net")
        tapButton(app, "chatNewGo")
        XCTAssertTrue(textShown(app, "no one there can be reached by chat", timeout: 15), describe(app))
    }

    /// Settings: who may start a chat, message requests, the lock window, the passcode changed in three steps (to a
    /// passphrase), Lock now and the new passcode, and Forget chat on this phone back to first use.
    func test83_chatSettingsPasscodeForgetOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUpWithPin(app, "730194")
        tapButton(app, "chatSettings")
        XCTAssertTrue(element(app, "chatWhoMayStart").waitForExistence(timeout: w(10)), describe(app))
        tapSwitch(app, "chatNotify")
        allowNotifications()
        tapButton(app, "chatChangePasscode")
        typeInto(app, "old-pin", "730194", secure: true)
        tapButton(app, "changeNext")
        app.buttons["Passphrase"].firstMatch.tap()
        typeInto(app, "new-passphrase", "seven green kites over the bay", secure: true)
        tapButton(app, "changeNext")
        typeInto(app, "new2-passphrase", "seven green kites over the bay", secure: true)
        tapButton(app, "changeNext")
        XCTAssertTrue(shownCI(app, "The new passcode is in place.", timeout: 20), "the new passcode\n\(describe(app))")
        shot("83-settings")
        goBack(app)
        tapButton(app, "chatLockNow")
        XCTAssertTrue(element(app, "chatLocked").waitForExistence(timeout: w(10)))
        typeInto(app, "unlock-passphrase", "seven green kites over the bay", secure: true)
        tapButton(app, "chatUnlock")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(20)), "the new passphrase opens\n\(describe(app))")
        tapButton(app, "chatSettings")
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        forget.tap()
        XCTAssertTrue(element(app, "chatSetupIntro").waitForExistence(timeout: w(20)), "back to first use\n\(describe(app))")
    }

    /// Once a day: a relaunch on the same boot opens without the passcode; Lock now asks again whatever the window.
    func test84_chatDailyWindowOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUpWithPin(app, "915372", daily: true)
        app.terminate()
        let again = launch(extra: Self.demoChat)
        chatTab(again)
        // the made-up relay lives in the app's memory: a new launch has forgotten this phone's device, so chat opens
        // (no passcode) and then says the device is gone -- either way the store opened without the passcode
        let list = element(again, "chatList"), gone = element(again, "chatForgetRemoved"), locked = element(again, "chatLocked")
        let end = Date().addingTimeInterval(w(20))
        while Date() < end && !list.exists && !gone.exists && !locked.exists { usleep(300_000) }
        if locked.exists { shot("fail-84-daily") }
        XCTAssertFalse(locked.exists, "once a day: no passcode on the same boot\n\(describe(again))")
        XCTAssertTrue(list.exists || gone.exists, describe(again))
    }

    /// hearth-chat-core 0.1.1's stale devices: Cat sets chat up again while in a group; the app learns the new safety
    /// number, takes it, and "Remove old devices" commits the old device out.
    func test90_chatStaleDevicesOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUpWithPin(app, "602913")
        tapButton(app, "chatNew")
        app.buttons["Group"].firstMatch.tap()
        typeInto(app, "chatNewName", "Stale test")
        typeInto(app, "chatNewAddress", "bob@example.net\ncat@example.net")
        tapButton(app, "chatNewGo")
        XCTAssertTrue(textShown(app, "Hi from Cat.", timeout: 25), describe(app))
        typeInto(app, "chatComposer", "Cat, please set chat up again.")
        tapButton(app, "chatSend")
        XCTAssertTrue(element(app, "sentMark").waitForExistence(timeout: w(10)))
        sleep(3)                                    // Cat's new device and identity, on the made-up relay
        tapButton(app, "chatInfo")
        tapButton(app, "verify-cat@example.net")
        tapButton(app, "acceptNewSafety", timeout: 20)
        goBack(app)
        tapButton(app, "chatRemoveStale", timeout: 20)
        shot("90-stale")
        goBack(app)
        XCTAssertTrue(textShown(app, "You took the old devices of cat@example.net out.", timeout: 20), describe(app))
    }

    // MARK: review 4 (2026-12-31)

    /// The realm cannot say whether the account has chat elsewhere: first use waits ("Check again"), never sets up blind.
    func test91_chatIdentityUnknownOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat + ["-HearthDemoChatIdentityDown"])
        chatTab(app)
        XCTAssertTrue(element(app, "chatSetupUnknown").waitForExistence(timeout: w(20)), describe(app))
        XCTAssertTrue(shownCI(app, "Could not check whether chat is already set up on this account"))
        let go = app.buttons["chatSetupGo"].firstMatch
        for _ in 0..<6 where !go.exists { app.swipeUp() }
        XCTAssertFalse(go.isEnabled, "no setup while the answer is unknown")
        shot("91-unknown")
        for _ in 0..<6 where !app.buttons["chatSetupCheckAgain"].exists { app.swipeDown() }
        tapButton(app, "chatSetupCheckAgain")
        XCTAssertTrue(waitGone(element(app, "chatSetupUnknown")), "the realm answered: setup may go on")
        chatSetUpWithPin(app, "481920")
    }

    /// Forget while the realm cannot be reached: erased here, said truthfully, the removal kept and sent later.
    func test92_chatForgetWhileRealmDownOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat + ["-HearthDemoChatDeleteDown"])
        chatTab(app)
        chatSetUpWithPin(app, "550913")
        tapButton(app, "chatSettings")
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        XCTAssertTrue(shownCI(app, "as soon as the realm can be reached"), "the dialog says what will happen")
        forget.tap()
        XCTAssertTrue(element(app, "chatSetupIntro").waitForExistence(timeout: w(20)), describe(app))
        XCTAssertTrue(shownCI(app, "still listed among your chat devices", timeout: 10), "said plainly\n\(describe(app))")
        shot("92-pending")
        XCTAssertTrue(shownCI(app, "is still listed on your account", timeout: 5), "the removal waits\n\(describe(app))")
        // the next start of the tab tries again; the realm answers now
        tab(app, "Mail"); tab(app, "Chat")
        let still = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "is still listed on your account")).firstMatch
        XCTAssertTrue(waitGone(still, timeout: 20), "the removal went through\n\(describe(app))")
    }

    /// The store is here but its Keychain key is gone (a restore): chat says it cannot be opened, offers to start
    /// again, and the right passcode is not counted wrong.
    func test93_chatKeyGoneOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUpWithPin(app, "773018")
        app.terminate()
        let again = launch(extra: Self.demoChat + ["-HearthDemoChatDropSecret"])
        chatTab(again)
        XCTAssertTrue(element(again, "chatLocked").waitForExistence(timeout: w(20)), describe(again))
        typeInto(again, "unlock-pin", "773018", secure: true)
        tapButton(again, "chatUnlock")
        XCTAssertTrue(element(again, "chatUnreadable").waitForExistence(timeout: w(20)), "not \"That is not the passcode\"\n\(describe(again))")
        XCTAssertFalse(shownCI(again, "That is not the passcode", timeout: 1))
        shot("93-unreadable")
        tapButton(again, "chatSetUpAgain")
        XCTAssertTrue(element(again, "chatSetupIntro").waitForExistence(timeout: w(20)), describe(again))
    }

    // MARK: 0.13.1 (hearth-chat-core 0.1.2, hearthd 0.144.0)

    /// An account with a second factor sets chat up again: the realm asks for a code (a wrong one said so), then takes it.
    func test95_chatIdentityCodeOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat + ["-HearthDemoChat2FA"])
        chatTab(app)
        chatSetUpWithPin(app, "640812")
        tapButton(app, "chatSettings")
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        forget.tap()
        chatSetUpWithPin(app, "640812", expectList: false)
        XCTAssertTrue(element(app, "chatCode").waitForExistence(timeout: w(30)), "the code box\n\(describe(app))")
        XCTAssertTrue(shownCI(app, "needs a code"))
        typeInto(app, "chatCode", "000000")
        tapButton(app, "chatCodeGo")
        XCTAssertTrue(shownCI(app, "That code is not right", timeout: 15), describe(app))
        shot("95-code")
        typeInto(app, "chatCode", "123456")
        tapButton(app, "chatCodeGo")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(20)), "published with the code\n\(describe(app))")
    }

    /// Bob removes this phone's device without the phone hearing of it and adds it back: another copy of a conversation
    /// the phone has. Nothing changes until the person chooses; Replace it switches.
    func test96_chatReplacedWelcomeOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUpWithPin(app, "318274")
        let req = app.buttons["Requests (1)"].firstMatch
        XCTAssertTrue(req.waitForExistence(timeout: w(20)), describe(app))
        req.tap()
        element(app, "conv-bob@example.net").tap()
        tapButton(app, "requestAccept")
        typeInto(app, "chatComposer", "Bob, add me back please.")
        tapButton(app, "chatSend")
        XCTAssertTrue(element(app, "offerWords").waitForExistence(timeout: w(30)), "the offer\n\(describe(app))")
        XCTAssertTrue(shownCI(app, "replaces the one you have with"))
        shot("96-offer")
        tapButton(app, "offerReplace")
        XCTAssertTrue(shownCI(app, "You switched to the offered copy", timeout: 20), describe(app))
        XCTAssertTrue(waitGone(element(app, "offerWords")))
    }

    /// An older copy of the store put back (a restored backup): refused as changed outside the app, no passcode counted.
    func test97_chatRollbackRefusedOffline() throws {
        var app = launch(reset: true, extra: Self.demoChat + ["-HearthDemoChatSnapshot"])
        chatTab(app)
        chatSetUpWithPin(app, "905126")
        // the copy is taken when the app first goes to the background (the store written as it locks)
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        unlockWithPin(app, "905126")
        // the store moves on past the copy: Bob's request accepted
        let req = app.buttons["Requests (1)"].firstMatch
        XCTAssertTrue(req.waitForExistence(timeout: w(20)), describe(app))
        req.tap()
        element(app, "conv-bob@example.net").tap()
        tapButton(app, "requestAccept")
        sleep(2)
        app.terminate()
        app = launch(extra: Self.demoChat + ["-HearthDemoChatRollback"])
        chatTab(app)
        let locked = element(app, "chatLocked"), tampered = element(app, "chatTampered")
        if !tampered.waitForExistence(timeout: w(10)) && locked.exists {
            typeInto(app, "unlock-pin", "905126", secure: true)
            tapButton(app, "chatUnlock")
        }
        if !tampered.waitForExistence(timeout: w(20)) { shot("fail-97") }
        XCTAssertTrue(tampered.exists, "the older copy refused\n\(describe(app))")
        shot("97-tampered")
        tapButton(app, "chatSetUpAgainTampered")
        XCTAssertTrue(element(app, "chatSetupIntro").waitForExistence(timeout: w(20)))
    }

    // MARK: live (a real realm; the operator's script runs the other side between the steps)

    var chatPin: String? { env["HEARTH_CHAT_PIN"].flatMap { $0.isEmpty ? nil : $0 } }
    var chatPeer: String? { env["HEARTH_CHAT_PEER"].flatMap { $0.isEmpty ? nil : $0 } }
    var chatPeer2: String? { env["HEARTH_CHAT_PEER2"].flatMap { $0.isEmpty ? nil : $0 } }
    var chatWords: String? { env["HEARTH_CHAT_WORDS"].flatMap { $0.isEmpty ? nil : $0 } }

    func liveChat() throws -> XCUIApplication {
        guard chatPin != nil else { throw XCTSkip("no live chat run configured") }
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Chat")
        XCTAssertTrue(element(app, "chatAlpha").waitForExistence(timeout: w(30)), describe(app))
        return app
    }

    /// Step 1: first use on the phone (the PIN from the environment), the device published.
    func test85_liveChatSetup() throws {
        let app = try liveChat()
        chatSetUpWithPin(app, chatPin!, daily: true)
        shot("85-live-setup")
    }

    /// Step 2 (after the peer started a chat and wrote): unlock, the request, accept, read the peer's words, answer.
    func test86_liveChatRequestAndAnswer() throws {
        let app = try liveChat()
        let asked = unlockWithPin(app, chatPin!, mustAsk: false)
        print("LIVE-CHAT relaunch within the day, same boot: passcode asked = \(asked)")
        let peer = chatPeer!
        let req = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Requests (")).firstMatch
        XCTAssertTrue(req.waitForExistence(timeout: w(60)), "the peer's request\n\(describe(app))")
        req.tap()
        let row = element(app, "conv-\(peer)")
        XCTAssertTrue(row.waitForExistence(timeout: w(20)), describe(app))
        row.tap()
        XCTAssertTrue(textShown(app, chatWords!, timeout: 30), "the peer's message decrypted on the phone\n\(describe(app))")
        tapButton(app, "requestAccept")
        typeInto(app, "chatComposer", "Answer from the iPhone \(chatWords!)")
        tapButton(app, "chatSend")
        XCTAssertTrue(element(app, "sentMark").waitForExistence(timeout: w(20)), "sent")
        shot("86-live-thread")
    }

    /// Step 3 (after the peer answered): the answer arrives live; the phone starts a group of three.
    func test87_liveChatLiveAndGroup() throws {
        let app = try liveChat()
        unlockWithPin(app, chatPin!, mustAsk: false)
        XCTAssertTrue(waitLabel(element(app, "chatLive"), contains: "Live", timeout: 30), "the WebSocket is live\n\(describe(app))")
        let row = element(app, "conv-\(chatPeer!)")
        XCTAssertTrue(row.waitForExistence(timeout: w(20)))
        row.tap()
        XCTAssertTrue(textShown(app, "Third \(chatWords!)", timeout: 120), "the peer's third message, live\n\(describe(app))")
        goBack(app)
        tapButton(app, "chatNew")
        app.buttons["Group"].firstMatch.tap()
        typeInto(app, "chatNewName", "Trio \(chatWords!)")
        typeInto(app, "chatNewAddress", "\(chatPeer!)\n\(chatPeer2!)")
        tapButton(app, "chatNewGo")
        XCTAssertTrue(textShown(app, "You started a group with", timeout: 30), describe(app))
        typeInto(app, "chatComposer", "Group hello \(chatWords!)")
        tapButton(app, "chatSend")
        XCTAssertTrue(element(app, "sentMark").waitForExistence(timeout: w(20)))
        shot("87-live-group")
    }

    /// Step 4 (after both peers wrote in the group): their words on the phone; the safety number with the peer (the
    /// operator compares it with the peer's own).
    func test88_liveChatGroupAndSafety() throws {
        let app = try liveChat()
        let asked = unlockWithPin(app, chatPin!, mustAsk: false)
        print("LIVE-CHAT relaunch within the day, same boot: passcode asked = \(asked)")
        let row = element(app, "conv-Trio \(chatWords!)")
        XCTAssertTrue(row.waitForExistence(timeout: w(30)), describe(app))
        row.tap()
        XCTAssertTrue(textShown(app, "Peer two \(chatWords!)", timeout: 60), "the second peer's message\n\(describe(app))")
        XCTAssertTrue(textShown(app, "Peer one \(chatWords!)", timeout: 60), "the first peer's message\n\(describe(app))")
        tapButton(app, "chatInfo")
        tapButton(app, "verify-\(chatPeer!)")
        let n = element(app, "safetyNumber")
        XCTAssertTrue(n.waitForExistence(timeout: w(20)))
        print("SAFETY-NUMBER-PHONE \(n.value as? String ?? "")")
        shot("88-live-safety")
    }

    /// Step 5 (after a restart of the Simulator): the passcode is asked whatever the window; Lock now; unlock again.
    func test89_liveChatAfterRestart() throws {
        let app = try liveChat()
        XCTAssertTrue(element(app, "chatLocked").waitForExistence(timeout: w(20)), "asked after the restart\n\(describe(app))")
        XCTAssertFalse(element(app, "chatList").exists, "nothing of chat before the passcode")
        print("LIVE-CHAT after a restart of the Simulator (window once a day): passcode asked = true")
        unlockWithPin(app, chatPin!)
        tapButton(app, "chatLockNow")
        XCTAssertTrue(element(app, "chatLocked").waitForExistence(timeout: w(10)))
        unlockWithPin(app, chatPin!)
        shot("89-live-after-restart")
    }

    /// Live, review 4: Forget chat on this phone (the realm answers: the device removed at once), then set chat up
    /// again as the same account (the existing identity's box ticked).
    func test94_liveChatForgetAndSetUpAgain() throws {
        let app = try liveChat()
        unlockWithPin(app, chatPin!, mustAsk: false)
        tapButton(app, "chatSettings")
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        forget.tap()
        XCTAssertTrue(element(app, "chatSetupIntro").waitForExistence(timeout: w(20)), describe(app))
        XCTAssertFalse(shownCI(app, "still listed", timeout: 2), "the realm answered: nothing pending")
        chatSetUpWithPin(app, chatPin!, daily: true)
        shot("94-live-set-up-again")
    }

    /// The authenticator code of the throwaway account (RFC 6238, SHA-1, 30 s, six digits) from the base32 secret in
    /// `HEARTH_CHAT_TOTP_FILE` (0600 on the Mac; never printed).
    func totp() -> String? {
        guard let p = env["HEARTH_CHAT_TOTP_FILE"], let raw = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0, value = 0
        var key = [UInt8]()
        for ch in raw.uppercased() where ch != "=" && !ch.isWhitespace {
            guard let i = alphabet.firstIndex(of: ch) else { return nil }
            value = (value << 5) | i; bits += 5
            if bits >= 8 { key.append(UInt8((value >> (bits - 8)) & 0xff)); bits -= 8 }
        }
        var counter = UInt64(Date().timeIntervalSince1970 / 30).bigEndian
        let msg = Data(bytes: &counter, count: 8)
        let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: SymmetricKey(data: Data(key))))
        let o = Int(mac[mac.count - 1] & 0x0f)
        let n = (UInt32(mac[o] & 0x7f) << 24) | (UInt32(mac[o + 1]) << 16) | (UInt32(mac[o + 2]) << 8) | UInt32(mac[o + 3])
        return String(format: "%06u", n % 1_000_000)
    }

    /// Live, 0.13.1: the account has a second factor now; Forget and set chat up again: the realm asks for a code,
    /// the authenticator's code confirms the new identity.
    func test98_liveIdentityCode() throws {
        guard env["HEARTH_CHAT_TOTP_FILE"] != nil else { throw XCTSkip("no second factor configured") }
        let app = try liveChat()
        unlockWithPin(app, chatPin!, mustAsk: false)
        tapButton(app, "chatSettings")
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        forget.tap()
        XCTAssertTrue(element(app, "chatSetupIntro").waitForExistence(timeout: w(20)), describe(app))
        chatSetUpPinUntilCode(app, chatPin!)
        XCTAssertTrue(element(app, "chatCode").waitForExistence(timeout: w(30)), "the realm asked for a code\n\(describe(app))")
        print("LIVE-CHAT identity replacement asked for a code: \(element(app, "chatCodeWords").label.prefix(60))")
        typeInto(app, "chatCode", "000000")
        tapButton(app, "chatCodeGo")
        XCTAssertTrue(shownCI(app, "That code is not right", timeout: 15), describe(app))
        // a fresh code (wait for a new 30-second step so the code was never used)
        let step = Int(Date().timeIntervalSince1970) % 30
        if step > 25 { sleep(UInt32(31 - step)) }
        typeInto(app, "chatCode", totp() ?? "")
        tapButton(app, "chatCodeGo")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "the identity published with the code\n\(describe(app))")
        print("LIVE-CHAT identity replacement confirmed with the authenticator code")
        shot("98-live-code")
    }

    func chatSetUpPinUntilCode(_ app: XCUIApplication, _ pin: String) {
        typeInto(app, "setup-pin", pin, secure: true)
        tapButton(app, "chatSetupGo")
        typeInto(app, "confirm-pin", pin, secure: true)
        let picker = element(app, "chatSetupWindow")
        for _ in 0..<4 where !picker.exists || !picker.isHittable { app.swipeUp() }
        picker.tap()
        let day = app.buttons["Once a day"].firstMatch
        if day.waitForExistence(timeout: w(5)) { day.tap() }
        tapSwitch(app, "chatSetupAck")
        if app.switches["chatSetupAckOther"].exists || element(app, "chatSetupAckOther").exists { tapSwitch(app, "chatSetupAckOther") }
        tapButton(app, "chatSetupGo")
    }

    /// Live, 0.13.1: the peer took this phone out of a conversation and added it back: "added back" (the phone saw
    /// the removal, so nothing needs confirming).
    func test99_liveAddedBack() throws {
        let app = try liveChat()
        unlockWithPin(app, chatPin!, mustAsk: false)
        let row = element(app, "conv-\(chatPeer!)")
        XCTAssertTrue(row.waitForExistence(timeout: w(30)), describe(app))
        row.tap()
        XCTAssertTrue(shownCI(app, "You were added back to this conversation", timeout: 60), describe(app))
        print("LIVE-CHAT added back: offer shown = \(element(app, "offerWords").exists)")
        shot("99-live-added-back")
    }
}
