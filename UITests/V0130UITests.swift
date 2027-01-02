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
        _ = b.waitForExistence(timeout: w(min(timeout, 3)))
        // look and scroll until the button is there and can be touched, or the time is up: a page can lay itself out again
        // after the first look (a list that loads its first section pushes the last rows below the fold and out of the
        // list), so "it exists" once is not enough
        let end = Date().addingTimeInterval(w(timeout))
        while Date() < end && !(b.exists && b.isHittable) {
            if !b.exists && b.waitForExistence(timeout: w(1)) { continue }
            app.swipeUp()
        }
        if !b.exists { shot("fail-\(id)") }
        XCTAssertTrue(b.exists, "no button \(id)\n\(describe(app))")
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
        // the tap can land while the screen is still settling: wait for the keyboard focus, tap again if it did not come
        for _ in 0..<3 where !hasFocus(any) {
            let end = Date().addingTimeInterval(w(3))
            while Date() < end && !hasFocus(any) { usleep(200_000) }
            if !hasFocus(any) { any.tap() }
        }
        any.typeText(text)
    }

    func hasFocus(_ e: XCUIElement) -> Bool { (e.value(forKey: "hasKeyboardFocus") as? Bool) ?? false }

    /// Text on screen holding `s`, case aside (iOS 18 shows a list's section header in capitals).
    func shownCI(_ app: XCUIApplication, _ s: String, timeout: TimeInterval = 10) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", s)).firstMatch.waitForExistence(timeout: w(timeout))
    }

    /// First use of chat (0.15.0): one sentence, one button -- nothing to type, nothing to save. The account that has chat
    /// elsewhere ticks its own box first. Then the conversations.
    func chatSetUp(_ app: XCUIApplication, expectList: Bool = true) {
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), "the first-use screen\n\(describe(app))")
        if element(app, "chatSetupUnknownWhy").exists { print("SETUP-UNKNOWN \(element(app, "chatSetupUnknownWhy").label)") }
        // the account had chat elsewhere already (a new identity here): its own box to tick
        if app.switches["chatSetupAckOther"].exists || element(app, "chatSetupAckOther").exists || shownCI(app, "already has chat on another", timeout: 2) {
            tapSwitch(app, "chatSetupAckOther")
        }
        tapButton(app, "chatSetupGo")
        guard expectList else { return }
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "chat open after first use\n\(describe(app))")
    }

    /// Chat settings has loaded its first section and its devices (the page lays itself out again when they come).
    func chatSettingsLoaded(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "chatWhoMayStart").waitForExistence(timeout: w(20)), "Chat settings\n\(describe(app))")
        XCTAssertTrue(shownCI(app, "(this phone)", timeout: 20), "the devices\n\(describe(app))")
    }

    /// Forget chat on this phone from the settings (the confirmation's button).
    func chatForget(_ app: XCUIApplication) {
        tapButton(app, "chatSettings")
        chatSettingsLoaded(app)
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        forget.tap()
    }

    // MARK: offline

    /// The alpha page, first use in one sentence and one button (no words, no passcode, no lock anywhere), Bob's request
    /// waiting, and a relaunch that opens chat again with nothing typed.
    func test81_chatAlphaAndOneButtonSetupOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        XCTAssertTrue(waitLabel(element(app, "chatAlpha"), contains: "alpha software"))
        tapButton(app, "chatAlphaLink")
        XCTAssertTrue(element(app, "alphaPage").waitForExistence(timeout: w(5)))
        XCTAssertTrue(textShown(app, "What may go wrong"))
        shot("81-alpha-page")
        goBack(app)
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(10)))
        // the whole of first use: a title, one sentence with the realm's name, one button
        XCTAssertEqual(element(app, "chatSetupTitle").label, "Private chat")
        XCTAssertTrue(element(app, "chatSetupSentence").label.hasPrefix("Only the people in a chat can read it. Not even "), element(app, "chatSetupSentence").label)
        XCTAssertFalse(element(app, "chatSetupSentence").label.contains("Hearth Vault"))
        XCTAssertEqual(app.buttons["chatSetupGo"].firstMatch.label, "Set up chat")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists, "nothing to type")
        XCTAssertFalse(shownCI(app, "four words", timeout: 1), "no words")
        XCTAssertFalse(shownCI(app, "passcode", timeout: 1), "no passcode")
        shot("81-one-button")
        tapButton(app, "chatSetupGo")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "chat open\n\(describe(app))")
        // Bob's request arrives (the made-up realm's other person)
        XCTAssertTrue(app.buttons["Requests (1)"].waitForExistence(timeout: w(20)), "Bob's message request\n\(describe(app))")
        XCTAssertFalse(app.buttons["chatLockNow"].exists, "chat has no lock of its own")
        shot("81-list")
        // a new launch: chat opens by itself, nothing asked
        app.terminate()
        let again = launch(extra: Self.demoChat)
        chatTab(again)
        let list = element(again, "chatList"), gone = element(again, "chatForgetRemoved"), reset = element(again, "chatReset")
        let end = Date().addingTimeInterval(w(20))
        while Date() < end && !list.exists && !gone.exists && !reset.exists { usleep(300_000) }
        XCTAssertFalse(element(again, "chatLocked").exists || again.secureTextFields.firstMatch.exists, "nothing is typed to open chat\n\(describe(again))")
        XCTAssertTrue(list.exists || gone.exists, "the store opened with the device key\n\(describe(again))")
    }

    /// Bob's request accepted, messages both ways, a reply and a reaction, a group of three named, the safety number
    /// and its QR, the verified mark, an unknown address refused in plain words.
    func test82_chatRequestMessagesGroupOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUp(app)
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

    /// Settings: who may start a chat, message requests, no lock items at all, Forget chat on this phone back to first use,
    /// and Start again (forget and a new device at once).
    func test83_chatSettingsForgetStartAgainOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUp(app)
        tapButton(app, "chatSettings")
        XCTAssertTrue(element(app, "chatWhoMayStart").waitForExistence(timeout: w(10)), describe(app))
        for id in ["chatLockWindow", "chatWipe", "chatSaveLock", "chatChangePasscode"] { XCTAssertFalse(element(app, id).exists, "no \(id)") }
        XCTAssertFalse(shownCI(app, "Ask for the passcode", timeout: 1))
        tapSwitch(app, "chatNotify")
        allowNotifications()
        shot("83-settings")
        // Start again: the phone is a new chat device, chat open at once, nothing typed
        tapButton(app, "chatStartAgain")
        let start = app.buttons["Start again"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: w(5)), describe(app))
        start.tap()
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "Start again leaves chat open\n\(describe(app))")
        chatForget(app)
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), "back to first use\n\(describe(app))")
    }

    /// A relaunch on the same boot opens chat with nothing typed (the device key is in the Keychain, not in the person's head).
    func test84_chatOpensWithoutTypingOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUp(app)
        app.terminate()
        let again = launch(extra: Self.demoChat)
        chatTab(again)
        // the made-up relay lives in the app's memory: a new launch has forgotten this phone's device, so chat opens and
        // then says the device is gone -- either way the store opened without anything typed
        let list = element(again, "chatList"), gone = element(again, "chatForgetRemoved")
        let end = Date().addingTimeInterval(w(20))
        while Date() < end && !list.exists && !gone.exists { usleep(300_000) }
        XCTAssertFalse(again.secureTextFields.firstMatch.exists || shownCI(again, "passcode", timeout: 1), "nothing is typed\n\(describe(again))")
        XCTAssertTrue(list.exists || gone.exists, describe(again))
    }

    /// hearth-chat-core 0.1.1's stale devices: Cat sets chat up again while in a group; the app learns the new safety
    /// number, takes it, and "Remove old devices" commits the old device out.
    func test90_chatStaleDevicesOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUp(app)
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
        XCTAssertTrue(go.waitForExistence(timeout: w(10)), describe(app))
        XCTAssertFalse(go.isEnabled, "no setup while the answer is unknown")
        shot("91-unknown")
        for _ in 0..<6 where !app.buttons["chatSetupCheckAgain"].exists { app.swipeDown() }
        tapButton(app, "chatSetupCheckAgain")
        XCTAssertTrue(waitGone(element(app, "chatSetupUnknown")), "the realm answered: setup may go on")
        chatSetUp(app)
    }

    /// Forget while the realm cannot be reached: erased here, said truthfully, the removal kept and sent later.
    func test92_chatForgetWhileRealmDownOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat + ["-HearthDemoChatDeleteDown"])
        chatTab(app)
        chatSetUp(app)
        tapButton(app, "chatSettings")
        chatSettingsLoaded(app)
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        XCTAssertTrue(shownCI(app, "as soon as the realm can be reached"), "the dialog says what will happen")
        forget.tap()
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), describe(app))
        XCTAssertTrue(shownCI(app, "still listed among your chat devices", timeout: 10), "said plainly\n\(describe(app))")
        shot("92-pending")
        XCTAssertTrue(shownCI(app, "is still listed on your account", timeout: 5), "the removal waits\n\(describe(app))")
        // the next start of the tab tries again; the realm answers now
        tab(app, "Mail"); tab(app, "Chat")
        let still = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "is still listed on your account")).firstMatch
        XCTAssertTrue(waitGone(still, timeout: 20), "the removal went through\n\(describe(app))")
    }

    /// The store is here but this phone's key for it is gone (a restore, the Keychain reset): chat cannot be opened and
    /// never will be -- it says it has been reset and offers the one button. Nothing typed, nothing counted.
    func test93_chatKeyGoneOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat + ["-HearthDemoChatProbe"])
        chatTab(app)
        chatSetUp(app)
        app.terminate()
        let again = launch(extra: Self.demoChat + ["-HearthDemoChatProbe", "-HearthDemoChatDropSecret"])
        chatTab(again)
        XCTAssertTrue(element(again, "chatReset").waitForExistence(timeout: w(20)), "the reset screen\n\(describe(again))")
        XCTAssertEqual(element(again, "chatReset").label, "Chat has been reset. Set it up again.")
        XCTAssertEqual(element(again, "chatResetProbe").label, "store:gone key:gone hint:gone epoch:gone", "everything local erased")
        shot("93-key-gone")
        tapButton(again, "chatResetGo")
        XCTAssertTrue(element(again, "chatSetupTitle").waitForExistence(timeout: w(20)), describe(again))
        chatSetUp(again)
    }

    // MARK: 0.13.1 (hearth-chat-core 0.1.2, hearthd 0.144.0)

    /// An account with a second factor sets chat up again: the realm asks for a code (a wrong one said so), then takes it.
    func test95_chatIdentityCodeOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat + ["-HearthDemoChat2FA"])
        chatTab(app)
        chatSetUp(app)
        chatForget(app)
        chatSetUp(app, expectList: false)
        XCTAssertTrue(element(app, "chatCode").waitForExistence(timeout: w(30)), "the code box\n\(describe(app))")
        XCTAssertTrue(shownCI(app, "needs a code"))
        typeInto(app, "chatCode", "000000")
        tapButton(app, "chatCodeGo")
        XCTAssertTrue(shownCI(app, "That code is not right", timeout: 15), describe(app))
        shot("95-code")
        typeInto(app, "chatCode", "123456")
        tapButton(app, "chatCodeGo")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(20)), "published with the code: chat is open\n\(describe(app))")
    }

    /// Bob removes this phone's device without the phone hearing of it and adds it back: another copy of a conversation
    /// the phone has. Nothing changes until the person chooses; Replace it switches.
    func test96_chatReplacedWelcomeOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUp(app)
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

    // MARK: 0.15.0: chat on the device key, and the reset

    /// First use in one sentence and one button, with the realm's name in the sentence; pressing it opens chat. Nothing in
    /// the screen asks for words, a passcode, a window or a wipe.
    func test100_chatSetupOneButtonOffline() throws {
        let app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), describe(app))
        XCTAssertEqual(element(app, "chatSetupTitle").label, "Private chat")
        XCTAssertTrue(app.buttons["chatSetupGo"].isHittable, "the button is in view without scrolling\n\(describe(app))")
        for bad in ["Save to password manager", "Print recovery sheet", "I saved them", "Options for this phone", "More options"] {
            XCTAssertFalse(app.buttons[bad].exists, bad)
        }
        XCTAssertFalse(element(app, "strictWords").exists)
        shot("100-private-chat")
        tapButton(app, "chatSetupGo")
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), describe(app))
    }

    /// A chat store from the alpha (nothing recorded beside it): never opened -- the reset screen, the store and the phone's
    /// own key gone (the probe line), then the one-button setup.
    func test101_resetOfAnAlphaStoreOffline() throws {
        let probe = "-HearthDemoChatProbe"
        var app = launch(reset: true, extra: Self.demoChat + [probe])
        chatTab(app)
        chatSetUp(app)
        app.terminate()
        app = launch(extra: Self.demoChat + [probe, "-HearthDemoChatForgetEpoch"])
        chatTab(app)
        XCTAssertTrue(element(app, "chatReset").waitForExistence(timeout: w(20)), "the reset screen\n\(describe(app))")
        XCTAssertEqual(element(app, "chatReset").label, "Chat has been reset. Set it up again.")
        XCTAssertEqual(element(app, "chatResetProbe").label, "store:gone key:gone hint:gone epoch:gone", "everything local erased")
        shot("101-reset")
        tapButton(app, "chatResetGo")
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), "the setup\n\(describe(app))")
        chatSetUp(app)
    }

    /// The relay was reset since the phone was set up (its epoch is higher): the same reset.
    func test102_resetByTheRelaysEpochOffline() throws {
        var app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUp(app)
        app.terminate()
        app = launch(extra: Self.demoChat + ["-HearthDemoChatProbe", "-HearthDemoChatEpoch", "2"])
        chatTab(app)
        XCTAssertTrue(element(app, "chatReset").waitForExistence(timeout: w(20)), "epoch 2 > 1\n\(describe(app))")
        XCTAssertEqual(element(app, "chatResetProbe").label, "store:gone key:gone hint:gone epoch:gone")
        tapButton(app, "chatResetGo")
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), describe(app))
        // set up again: the device is added with setup_epoch 2 (the relay takes no other)
        chatSetUp(app)
    }

    /// The relay has no chat identity for an account this phone thinks is set up (and knows no device of it): the same reset.
    func test103_resetWhenTheRelayLostTheIdentityOffline() throws {
        var app = launch(reset: true, extra: Self.demoChat)
        chatTab(app)
        chatSetUp(app)
        app.terminate()
        app = launch(extra: Self.demoChat + ["-HearthDemoChatProbe", "-HearthDemoChatNewRelay"])
        chatTab(app)
        XCTAssertTrue(element(app, "chatReset").waitForExistence(timeout: w(20)), "no identity on the relay\n\(describe(app))")
        XCTAssertEqual(element(app, "chatResetProbe").label, "store:gone key:gone hint:gone epoch:gone")
    }

    // MARK: live (a real realm; the operator's script runs the other side between the steps)

    var chatPeer: String? { env["HEARTH_CHAT_PEER"].flatMap { $0.isEmpty ? nil : $0 } }
    var chatPeer2: String? { env["HEARTH_CHAT_PEER2"].flatMap { $0.isEmpty ? nil : $0 } }
    var chatWords: String? { env["HEARTH_CHAT_WORDS"].flatMap { $0.isEmpty ? nil : $0 } }

    func liveChat() throws -> XCUIApplication {
        guard chatPeer != nil, chatWords != nil else { throw XCTSkip("no live chat run configured") }
        let app = launch()
        try requireSignedIn(app)
        tab(app, "Chat")
        XCTAssertTrue(element(app, "chatAlpha").waitForExistence(timeout: w(30)), describe(app))
        return app
    }

    /// Step 1: first use on the phone (one button), the device published.
    func test85_liveChatSetup() throws {
        let app = try liveChat()
        chatSetUp(app)
        shot("85-live-setup")
    }

    /// Step 2 (after the peer started a chat and wrote): chat opens by itself, the request, accept, read the peer's words, answer.
    func test86_liveChatRequestAndAnswer() throws {
        let app = try liveChat()
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "chat opens with nothing typed\n\(describe(app))")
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
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), describe(app))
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
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), describe(app))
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

    /// Step 5 (after a restart of the Simulator): chat opens by itself again, nothing typed.
    func test89_liveChatAfterRestart() throws {
        let app = try liveChat()
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), "open after the restart with nothing typed\n\(describe(app))")
        XCTAssertFalse(element(app, "chatLocked").exists)
        shot("89-live-after-restart")
    }

    /// Live, review 4: Forget chat on this phone (the realm answers: the device removed at once), then set chat up
    /// again as the same account (the existing identity's box ticked).
    func test94_liveChatForgetAndSetUpAgain() throws {
        let app = try liveChat()
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), describe(app))
        tapButton(app, "chatSettings")
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        forget.tap()
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), describe(app))
        XCTAssertFalse(shownCI(app, "still listed", timeout: 2), "the realm answered: nothing pending")
        chatSetUp(app)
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
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), describe(app))
        tapButton(app, "chatSettings")
        tapButton(app, "chatForget")
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: w(5)))
        forget.tap()
        XCTAssertTrue(element(app, "chatSetupTitle").waitForExistence(timeout: w(20)), describe(app))
        chatSetUp(app, expectList: false)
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

    /// Live, 0.13.1: the peer took this phone out of a conversation and added it back: "added back" (the phone saw
    /// the removal, so nothing needs confirming).
    func test99_liveAddedBack() throws {
        let app = try liveChat()
        XCTAssertTrue(element(app, "chatList").waitForExistence(timeout: w(30)), describe(app))
        let row = element(app, "conv-\(chatPeer!)")
        XCTAssertTrue(row.waitForExistence(timeout: w(30)), describe(app))
        row.tap()
        XCTAssertTrue(shownCI(app, "You were added back to this conversation", timeout: 60), describe(app))
        print("LIVE-CHAT added back: offer shown = \(element(app, "offerWords").exists)")
        shot("99-live-added-back")
    }
}
