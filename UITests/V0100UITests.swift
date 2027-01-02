import XCTest

/// 0.10.0: HTML mail the way Roundcube shows it (remote content blocked until Allow -- not one network request before
/// it on the Amazon mail --, the bar with Allow once / Always allow from, the four levels, trusted senders, Show
/// messages as, the link check, the mail's own dark mode off) and the entire email (Details, the raw Headers, View
/// source with the parts, Save as .eml, Forward as attachment). test70-73 run with no suite (CI): the made-up suite
/// with `-HearthDemo0100`, its "Your order has shipped" being the scrubbed Amazon shipping mail.
extension HearthUITests {
    func demoSuite0100(_ extra: [String] = []) -> XCUIApplication {
        let app = launch(reset: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSuite", "-HearthDemoPhoneContacts",
                                              "-HearthDemo0100", "-HearthCountRemote"] + extra)
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))
        return app
    }

    /// The page's network requests as the message shows them under `-HearthCountRemote` (nil: not counted yet).
    func remoteRequests(_ app: XCUIApplication) -> Int? {
        let l = element(app, "remoteRequestCount").label
        guard let n = l.split(separator: ":").last.map({ $0.trimmingCharacters(in: .whitespaces) }) else { return nil }
        return Int(n)
    }

    /// Waits for the count to be known, then the time the page's late loads would take, and answers it.
    func settledRemoteRequests(_ app: XCUIApplication) -> Int? {
        let c = element(app, "remoteRequestCount")
        for _ in 0..<8 where !c.exists { app.swipeUp(); sleep(1) }
        for _ in 0..<Int(w(20)) where remoteRequests(app) == nil { sleep(1) }
        sleep(UInt32(w(7)))
        return remoteRequests(app)
    }

    func openAmazon(_ app: XCUIApplication) {
        // an iPad keeps the message open beside the list: another one first, so the Amazon mail opens afresh
        if !isPhone, messageOpen(app) {
            row(app, "Minutes of the meeting").tap()
            sleep(2)
        }
        let r = row(app, "Your order has shipped")
        XCTAssertTrue(r.waitForExistence(timeout: 15), describe(app))
        r.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), describe(app))
        sleep(2)
    }

    func backToMailList0100(_ app: XCUIApplication) {
        if isPhone { goBack(app) }
        XCTAssertTrue(row(app, "Your order has shipped").waitForExistence(timeout: 10), describe(app))
    }

    func bannerShown(_ app: XCUIApplication, timeout: TimeInterval = 10) -> Bool {
        element(app, "remoteContentBanner").waitForExistence(timeout: timeout)
    }

    func scrollToTop(_ app: XCUIApplication) {
        for _ in 0..<8 where !element(app, "messageSubject").isHittable { app.swipeDown(); usleep(300_000) }
    }

    func test70_remoteContentBlockedOffline() throws {
        let app = demoSuite0100(["-HearthAppearance", "light"])
        openAmazon(app)
        // Roundcube's bar, and not one request of the page left the device before Allow
        XCTAssertTrue(bannerShown(app), describe(app))
        XCTAssertTrue(textShown(app, "To protect your privacy remote content has been blocked."), describe(app))
        shot("700-amazon-blocked")
        let before = settledRemoteRequests(app)
        XCTAssertEqual(before, 0, "the Amazon mail asked the network before Allow: \(String(describing: before))")
        XCTAssertEqual(element(app, "remoteRulesState").label, "Blocking rules compiled")
        scrollToTop(app)
        // the menu: Allow once / Always allow from <sender>
        app.buttons["remoteAllowMenu"].firstMatch.tap()
        let once = menuItem(app, "remoteAllowOnce", "Allow once")
        XCTAssertTrue(once.waitForExistence(timeout: 5), describe(app))
        XCTAssertTrue(app.buttons["Always allow from shipment-tracking@amazon.example"].firstMatch.exists || element(app, "remoteAllowAlways").exists, describe(app))
        shot("701-allow-menu")
        once.tap()
        XCTAssertTrue(waitGone(element(app, "remoteContentBanner")), describe(app))
        // allowed: the page asks the internet now (the counter counts), tracking pixels still never
        let after = settledRemoteRequests(app)
        XCTAssertGreaterThan(after ?? 0, 0, "allowed, the mail's fonts and images are asked for")
        scrollToTop(app)
        shot("702-allowed-once")
        // Allow once is for this opening only
        backToMailList0100(app)
        openAmazon(app)
        XCTAssertTrue(bannerShown(app), describe(app))
        // Always allow from the sender: loads now and the next time without asking
        app.buttons["remoteAllowMenu"].firstMatch.tap()
        menuItem(app, "remoteAllowAlways", "Always allow from shipment-tracking@amazon.example").tap()
        XCTAssertTrue(waitGone(element(app, "remoteContentBanner")), describe(app))
        backToMailList0100(app)
        openAmazon(app)
        sleep(3)
        XCTAssertFalse(element(app, "remoteContentBanner").exists, describe(app))
        shot("703-always-allowed")
    }

    func test71_remoteContentSettingsOffline() throws {
        let app = demoSuite0100(["-HearthAppearance", "light"])
        // a trusted sender to start with
        openAmazon(app)
        XCTAssertTrue(bannerShown(app), describe(app))
        app.buttons["remoteAllowMenu"].firstMatch.tap()
        menuItem(app, "remoteAllowAlways", "Always allow from shipment-tracking@amazon.example").tap()
        XCTAssertTrue(waitGone(element(app, "remoteContentBanner")), describe(app))
        backToMailList0100(app)
        // Settings > Mail: reading
        tab(app, "Settings")
        XCTAssertTrue(element(app, "settingsModifyDomains").waitForExistence(timeout: 15), describe(app))
        for _ in 0..<8 where !(element(app, "showAsPicker").exists && element(app, "showAsPicker").isHittable) { app.swipeUp(); sleep(1) }
        XCTAssertTrue(waitLabel(element(app, "remotePolicyPicker"), contains: "From trusted senders"), describe(app))
        XCTAssertTrue(waitLabel(element(app, "showAsPicker"), contains: "HTML"), describe(app))
        shot("710-settings-reading")
        // the four levels
        element(app, "remotePolicyPicker").tap()
        for level in ["Never", "From my contacts", "From trusted senders", "Always"] {
            XCTAssertTrue(app.buttons[level].firstMatch.waitForExistence(timeout: 5), "\(level): " + describe(app))
        }
        shot("711-four-levels")
        app.buttons["Never"].firstMatch.tap()
        sleep(1)
        // the trusted senders: the one added, then removed
        element(app, "trustedSendersLink").tap()
        let remove = app.buttons["trustedRemove-shipment-tracking@amazon.example"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10), describe(app))
        shot("712-trusted-senders")
        remove.tap()
        XCTAssertTrue(element(app, "trustedSendersEmpty").waitForExistence(timeout: 5), describe(app))
        goBack(app)
        // Never: the bar every time
        tab(app, "Mail")
        openAmazon(app)
        XCTAssertTrue(bannerShown(app), describe(app))
        backToMailList0100(app)
        // From my contacts: Amazon is a card of the suite's contacts, Sender 2 is not
        tab(app, "Settings")
        for _ in 0..<8 where !(element(app, "remotePolicyPicker").exists && element(app, "remotePolicyPicker").isHittable) { app.swipeUp(); sleep(1) }
        choose(app, picker: "remotePolicyPicker", "From my contacts")
        tab(app, "Mail")
        openAmazon(app)
        sleep(3)
        XCTAssertFalse(element(app, "remoteContentBanner").exists, "a contact's mail loads: " + describe(app))
        shot("713-from-my-contacts")
        backToMailList0100(app)
        row(app, "Lunch on Friday?").tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), describe(app))
        XCTAssertTrue(bannerShown(app), "not a contact: blocked " + describe(app))
        if isPhone { goBack(app) }
        // Always: no bar for anyone
        tab(app, "Settings")
        for _ in 0..<8 where !(element(app, "remotePolicyPicker").exists && element(app, "remotePolicyPicker").isHittable) { app.swipeUp(); sleep(1) }
        choose(app, picker: "remotePolicyPicker", "Always")
        // Show messages as: Plain text
        choose(app, picker: "showAsPicker", "Plain text")
        tab(app, "Mail")
        row(app, "Lunch on Friday?").tap()
        XCTAssertTrue(waitLabel(element(app, "messageText"), contains: "The menu is attached"), describe(app))
        XCTAssertFalse(app.webViews.firstMatch.exists, describe(app))
        // the message's own switch: HTML
        app.buttons["plainLink"].firstMatch.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), describe(app))
        sleep(2)
        XCTAssertFalse(element(app, "remoteContentBanner").exists, describe(app))
        shot("714-always-and-html-switch")
    }

    func test72_headersSourceForwardOffline() throws {
        let app = demoSuite0100(["-HearthAppearance", "light"])
        openAmazon(app)
        // Details under the sender
        app.buttons["detailsLink"].firstMatch.tap()
        XCTAssertTrue(element(app, "messageDetails").waitForExistence(timeout: 5), describe(app))
        XCTAssertTrue(textShown(app, "Amazon.com <shipment-tracking@amazon.example>"), describe(app))
        shot("720-details")
        // Headers: the block as received, searchable, copyable
        app.buttons["headersLink"].firstMatch.tap()
        let text = element(app, "headersText")
        XCTAssertTrue(waitLabel(text, contains: "MIME-Version: 1.0", timeout: 10), describe(app))
        XCTAssertTrue(text.label.contains("Content-Type: multipart/alternative"), text.label)
        shot("721-headers")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), describe(app))
        search.tap()
        search.typeText("mime")
        XCTAssertTrue(waitLabel(text, contains: "MIME-Version"), describe(app))
        XCTAssertFalse(text.label.contains("Subject:"), text.label)
        shot("722-headers-found")
        // the search field holds the bar (and the first tap) while it is active: closed first
        for name in ["Cancel", "Close"] where !app.buttons["headersDone"].firstMatch.exists && app.buttons[name].firstMatch.exists {
            app.buttons[name].firstMatch.tap(); sleep(1)
        }
        for _ in 0..<2 where !app.buttons["Copied"].firstMatch.exists {
            app.buttons["headersCopy"].firstMatch.tap()
            _ = app.buttons["Copied"].firstMatch.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.buttons["Copied"].firstMatch.exists || textShown(app, "Copied"), describe(app))
        XCTAssertTrue(app.buttons["headersDone"].firstMatch.waitForExistence(timeout: 5), describe(app))
        app.buttons["headersDone"].firstMatch.tap()
        XCTAssertTrue(waitGone(element(app, "headersText")), describe(app))
        // View source: the raw message, its parts, Share .eml
        app.buttons["messageMore"].firstMatch.tap()
        menuItem(app, "viewSourceButton", "View source").tap()
        let src = element(app, "sourceText")
        XCTAssertTrue(src.waitForExistence(timeout: 15), describe(app))
        XCTAssertTrue(src.label.contains("Content-Transfer-Encoding: 8bit"), String(src.label.prefix(300)))
        XCTAssertTrue(element(app, "sourcePart-1").exists && element(app, "sourcePart-2").exists, describe(app))
        XCTAssertTrue(element(app, "sourceShare").exists, describe(app))
        shot("723-source")
        element(app, "sourcePart-1").tap()
        sleep(3)
        shot("724-part-quick-look")
        // Quick Look closed, then the source (an iPad shows both as sheets: Done may close either)
        for _ in 0..<5 where element(app, "sourceText").exists {
            let done = app.buttons["sourceDone"].firstMatch
            let close = app.buttons.matching(NSPredicate(format: "label ==[c] 'close'")).firstMatch
            if close.exists && close.isHittable { close.tap() }
            else if done.exists && done.isHittable { done.tap() }
            else if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
            sleep(2)
        }
        XCTAssertTrue(waitGone(element(app, "sourceText")), describe(app))
        // Forward as attachment: the .eml on a new message, sent as message/rfc822 (the demo suite refuses otherwise)
        app.buttons["messageMore"].firstMatch.tap()
        menuItem(app, "forwardAsAttachmentButton", "Forward as attachment").tap()
        let to = app.textFields["toField"].firstMatch
        XCTAssertTrue(to.waitForExistence(timeout: 15), describe(app))
        let eml = app.staticTexts["Your order has shipped.eml"].firstMatch
        for _ in 0..<3 where !eml.waitForExistence(timeout: 3) { app.swipeUp() }
        if !eml.exists { shot("fail-725-no-eml") }
        XCTAssertTrue(eml.exists, describe(app))
        shot("725-forward-as-attachment")
        for _ in 0..<3 where !app.textFields["toField"].firstMatch.exists { app.swipeDown(velocity: .slow); sleep(1) }
        to.tap()
        to.typeText("friend@example.net")
        app.buttons["sendButton"].firstMatch.tap()
        let sent = waitGone(app.textFields["toField"].firstMatch, timeout: 20)
        if !sent { shot("fail-725-send") }
        XCTAssertTrue(sent, "the send was refused: " + describe(app))
        // Save as .eml: the share sheet
        app.buttons["messageMore"].firstMatch.tap()
        menuItem(app, "saveEmlButton", "Save as .eml").tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        let shown = sheet.waitForExistence(timeout: 15) || app.buttons["Save to Files"].firstMatch.exists
        shot("726-save-eml")
        XCTAssertTrue(shown, describe(app))
    }

    /// The part of an element on the screen (above the tab bar), cut from a screenshot of the screen.
    func visible(_ e: XCUIElement, in app: XCUIApplication) -> UIImage {
        let screen = XCUIScreen.main.screenshot().image
        let win = app.windows.firstMatch.frame
        var r = e.frame.intersection(CGRect(x: win.minX, y: win.minY, width: win.width, height: win.height - 130))
        if r.isNull || r.height < 20 { r = win }
        guard let cg = screen.cgImage else { return screen }
        let k = CGFloat(cg.width) / win.width
        guard let cut = cg.cropping(to: CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k)) else { return screen }
        return UIImage(cgImage: cut)
    }

    /// The share of dark pixels in a screenshot (luminance under 0.35), on a 64 x 64 sample.
    func darkShare(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        let n = 64
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var dark = 0
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            if 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.35 { dark += 1 }
        }
        return Double(dark) / Double(n * n)
    }

    func test73_linkCheckAndDarkPhoneOffline() throws {
        let app = demoSuite0100(["-HearthAppearance", "dark"])
        openAmazon(app)
        XCTAssertTrue(bannerShown(app), describe(app))
        // the mail's own dark-mode CSS is off: on a dark phone it stays the light card it was made as
        sleep(3)
        let web = app.webViews.firstMatch
        let share = darkShare(visible(web, in: app))
        shot("730-amazon-dark-phone")
        XCTAssertLessThan(share, 0.35, "the mail painted itself dark: \(Int(share * 100)) % dark")
        // an outside link: its real host and its address without the tracking
        let link = web.links["Track your package"].firstMatch
        // a web view calls its links hittable when they are off the screen: scrolled until it is above the tab bar
        let bottom = app.windows.firstMatch.frame.maxY - 160
        for _ in 0..<30 where !(link.exists && link.frame.maxY < bottom && link.frame.minY > 120) {
            if link.exists && link.frame.minY <= 120 { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
        }
        let links = (0..<min(web.links.count, 40)).map { web.links.element(boundBy: $0).label }
        XCTAssertTrue(link.exists, "links: \(links)")
        print("V10-LINK frame=\(link.frame) hittable=\(link.isHittable)")
        link.tap()
        let host = element(app, "linkHost")
        if !host.waitForExistence(timeout: 10) { shot("fail-731-link") }
        XCTAssertTrue(host.exists, describe(app))
        XCTAssertEqual(host.label, "shop.example")
        XCTAssertTrue(waitLabel(element(app, "linkAddress"), contains: "https://shop.example/item/7?color=red"), describe(app))
        XCTAssertFalse(element(app, "linkAddress").label.contains("utm_"), element(app, "linkAddress").label)
        XCTAssertTrue(waitLabel(element(app, "linkTrackingRemoved"), contains: "utm_source, utm_medium, fbclid, gclid, mc_eid"), describe(app))
        XCTAssertTrue(app.buttons["linkOpenAsIs"].firstMatch.exists, describe(app))
        shot("731-link-check")
        app.buttons["linkCancel"].firstMatch.tap()
        XCTAssertTrue(waitGone(host), describe(app))
    }

    /// Live on the suite as the signed-in account: the Amazon copy put in its INBOX by IMAP APPEND (subject below) --
    /// blocked with no request before Allow, the real header block, the source with its parts, Allow once, and
    /// Forward as attachment to the account itself.
    /// 0.15.0: a fresh install with accounts offers an Entry Code once ("Not now" answers it), opens to the mail without one,
    /// has no Face ID lock any more, and does not ask again at the next launch. Settings has the Entry Code row, Off.
    func test75_entryCodeOfferedOnceAndOffByDefaultOffline() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-HearthResetState", "-HearthSimulateOffline", "-HearthDemoAccounts"]
        app.launch()
        XCTAssertTrue(element(app, "entryOfferTitle").waitForExistence(timeout: w(30)), "the offer\n\(describe(app))")
        XCTAssertFalse(app.buttons["unlockButton"].exists, describe(app))
        tapButton(app, "entryOfferNotNow")
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(30)), describe(app))
        tab(app, "Settings")
        XCTAssertFalse(app.switches["lockToggle"].exists, "the Face ID switch is gone")
        let row = app.buttons["entryCodeRow"].firstMatch
        for _ in 0..<6 where !row.exists { app.swipeUp(); sleep(1) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), describe(app))
        XCTAssertTrue(row.label.contains("Off"), row.label)
        // a relaunch, nothing chosen: no gate, no second offer
        app.terminate()
        app.launchArguments = ["-HearthSimulateOffline"]
        app.launch()
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: w(30)), describe(app))
        XCTAssertFalse(element(app, "entryOfferTitle").exists, describe(app))
        XCTAssertFalse(element(app, "entryGateTitle").exists, describe(app))
    }

    func test74_amazonRoundcubeWayLive() throws {
        let app = launch(extra: ["-HearthCountRemote"])
        try requireSignedIn(app)
        let subject = "Shipped 1 item: Snacks & Sweets (scrubbed test copy)"
        tab(app, "Mail")
        app.descendants(matching: .any)["mailList"].firstMatch.swipeDown()
        sleep(3)
        let r = row(app, subject)
        XCTAssertTrue(r.waitForExistence(timeout: 30), describe(app))
        r.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30), describe(app))
        XCTAssertTrue(bannerShown(app, timeout: 20), describe(app))
        sleep(2)
        shot("740-live-amazon-blocked")
        let before = settledRemoteRequests(app)
        print("V10-PROOF requests-before-allow=\(String(describing: before))")
        XCTAssertEqual(before, 0)
        scrollToTop(app)
        // the header block as the server keeps it
        app.buttons["headersLink"].firstMatch.tap()
        let h = element(app, "headersText")
        XCTAssertTrue(waitLabel(h, contains: "Message-ID: <ios0100-amazon", timeout: 20), describe(app))
        print("V10-PROOF headers-first-line=\(h.label.split(separator: "\n").first ?? "")")
        shot("741-live-headers")
        app.buttons["headersDone"].firstMatch.tap()
        sleep(1)
        // the source (mail-raw) and its parts
        app.buttons["messageMore"].firstMatch.tap()
        menuItem(app, "viewSourceButton", "View source").tap()
        let src = element(app, "sourceText")
        XCTAssertTrue(src.waitForExistence(timeout: 30), describe(app))
        XCTAssertTrue(src.label.contains("Content-Transfer-Encoding: 8bit"), String(src.label.prefix(300)))
        print("V10-PROOF source-size=\(element(app, "sourceSize").label)")
        XCTAssertTrue(element(app, "sourceSize").label.contains("SHA-256 matches"), element(app, "sourceSize").label)
        print("V10-PROOF source-parts=\(element(app, "sourcePart-1").exists)/\(element(app, "sourcePart-2").exists) chars=\(src.label.count)")
        shot("742-live-source")
        app.buttons["sourceDone"].firstMatch.tap()
        sleep(1)
        // Allow once: the fonts and images asked for now
        app.buttons["remoteAllowButton"].firstMatch.tap()
        XCTAssertTrue(waitGone(element(app, "remoteContentBanner")), describe(app))
        let after = settledRemoteRequests(app)
        print("V10-PROOF requests-after-allow=\(String(describing: after))")
        scrollToTop(app)
        shot("743-live-allowed")
        // Forward as attachment to the account itself
        guard let to = user else { return }
        app.buttons["messageMore"].firstMatch.tap()
        menuItem(app, "forwardAsAttachmentButton", "Forward as attachment").tap()
        let toField = app.textFields["toField"].firstMatch
        XCTAssertTrue(toField.waitForExistence(timeout: 30), describe(app))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '.eml'")).firstMatch.waitForExistence(timeout: 10), describe(app))
        shot("744-live-forward-as-attachment")
        toField.tap()
        toField.typeText(to)
        app.buttons["sendButton"].firstMatch.tap()
        XCTAssertTrue(waitGone(toField, timeout: 60), "the send was refused: " + describe(app))
        print("V10-PROOF forwarded-as-attachment to own address")
    }
}
