import XCTest
import HearthAPI
import HearthAuth
@testable import HearthEntry
@testable import HearthChatKit

// The Entry Code (0.15.0): the rules, the hash, the wrong-code wait, the timeout, the vault -- the twin of
// hearth-android's EntryLogicTest and EntryVaultTest, with a clock the tests move.

final class TestClock: EntryClock, @unchecked Sendable {
    var wallMs: Int64 = 1_800_000_000_000
    var monoMs: Int64 = 5_000_000
    var bootId = "boot-1"
    func wall() -> Int64 { wallMs }
    func mono() -> Int64 { monoMs }
    func boot() -> String { bootId }
    func advance(_ ms: Int64) { wallMs += ms; monoMs += ms }
}

final class MemoryEntryStorage: EntryStorage {
    var data: Data?
    func load() -> Data? { data }
    func save(_ d: Data) { data = d }
    func remove() { data = nil }
}

final class EntryCodeTests: XCTestCase {
    // MARK: the rules

    func testCharactersAreFourToThirtyTwo() {
        XCTAssertNotNil(EntryRules.problem(kind: .text, text: "abc", picks: []))
        XCTAssertNil(EntryRules.problem(kind: .text, text: "abcd", picks: []))
        XCTAssertNil(EntryRules.problem(kind: .text, text: String(repeating: "x", count: 32), picks: []))
        XCTAssertNotNil(EntryRules.problem(kind: .text, text: String(repeating: "x", count: 33), picks: []))
        // counted as people count them after normalising: an e with an accent is one
        XCTAssertNil(EntryRules.problem(kind: .text, text: "e\u{301}e\u{301}e\u{301}e\u{301}", picks: []))
    }

    func testPicturesAreFourToTenFromTheGridAndRepeatsAreAllowed() {
        XCTAssertNotNil(EntryRules.problem(kind: .animals, text: "", picks: ["dog", "cat", "owl"]))
        XCTAssertNil(EntryRules.problem(kind: .animals, text: "", picks: ["dog", "dog", "dog", "dog"]))
        XCTAssertNil(EntryRules.problem(kind: .cars, text: "", picks: ["car", "bus", "train", "rocket", "ship"]))
        XCTAssertNotNil(EntryRules.problem(kind: .cars, text: "", picks: ["pizza", "bus", "train", "rocket"]), "a food is not on the cars grid")
        XCTAssertNil(EntryRules.problem(kind: .foods, text: "", picks: Array(EntryPictures.names(.foods).prefix(10))))
        XCTAssertNotNil(EntryRules.problem(kind: .foods, text: "", picks: Array(EntryPictures.names(.foods).prefix(11))))
    }

    func testEveryGridHasTwentyFourDistinctPicturesAndTheAnimalsAreTheChatGrids() {
        for k in [EntryKind.animals, .cars, .foods] {
            let n = EntryPictures.names(k)
            XCTAssertEqual(n.count, 24, "\(k)")
            XCTAssertEqual(Set(n).count, 24, "\(k)")
        }
        XCTAssertEqual(EntryPictures.animals, Animals.names, "the same 24 names in the core's order")
        XCTAssertEqual(Set(EntryPictures.cars.map(\.glyph)).count, 24)
        XCTAssertEqual(Set(EntryPictures.foods.map(\.glyph)).count, 24)
        XCTAssertEqual(EntryPictures.label("fire-truck"), "Fire truck")
        XCTAssertNil(EntryPictures.glyph(.animals, "dog"), "animals are drawn, not glyphs")
        XCTAssertEqual(EntryPictures.glyph(.foods, "pizza"), "\u{1F355}")
    }

    func testTheKindIsPartOfTheSecret() {
        XCTAssertNotEqual(EntryRules.secret(kind: .text, text: "dog,cat,owl,frog", picks: []),
                          EntryRules.secret(kind: .animals, text: "", picks: ["dog", "cat", "owl", "frog"]))
    }

    // MARK: the hash

    func testHashMatchesOnlyTheSecretAndSaltsDiffer() throws {
        let a = try XCTUnwrap(EntryHashing.create("text:open sesame"))
        let b = try XCTUnwrap(EntryHashing.create("text:open sesame"))
        XCTAssertTrue(a.matches("text:open sesame"))
        XCTAssertFalse(a.matches("text:open sesamE"))
        XCTAssertNotEqual(a.salt, b.salt)
        XCTAssertNotEqual(a.hash, b.hash)
        XCTAssertEqual(a.hash.count, 32)
        // the known PBKDF2-HMAC-SHA256 test vector (RFC 7914 / well known): "password", "salt", 1 iteration
        let v = try XCTUnwrap(EntryHashing.derive("password", salt: Data("salt".utf8), iterations: 1))
        XCTAssertEqual(v.map { String(format: "%02x", $0) }.joined(), "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
    }

    // MARK: the wait

    func testTheWaitScheduleIsTheSpecs() {
        let m: Int64 = 60_000, h = 60 * m, d = 24 * h
        XCTAssertEqual((1...12).map { WrongCodeWait.after($0) },
                       [0, 0, 10 * m, h, 12 * h, d, 7 * d, 30 * d, 365 * d, 3650 * d, 36500 * d, 36500 * d])
    }

    func testTheWaitUsesTheLargerClockAndAClockSetBackCannotShortenIt() {
        let w: Int64 = 600_000
        XCTAssertEqual(WrongCodeWait.remaining(waitMs: w, startWall: 1000, startMono: 50, sameBoot: true, nowWall: 1000 + 100_000, nowMono: 50 + 100_000), 500_000)
        // the wall clock set back a day: the monotonic clock still counts
        XCTAssertEqual(WrongCodeWait.remaining(waitMs: w, startWall: 1_000_000, startMono: 50, sameBoot: true, nowWall: 1_000_000 - 86_400_000, nowMono: 50 + 200_000), 400_000)
        // after a restart only the wall clock is left
        XCTAssertEqual(WrongCodeWait.remaining(waitMs: w, startWall: 1000, startMono: 50, sameBoot: false, nowWall: 1000 + 100_000, nowMono: 5), 500_000)
        XCTAssertEqual(WrongCodeWait.remaining(waitMs: w, startWall: 1000, startMono: 50, sameBoot: true, nowWall: 1000 + 700_000, nowMono: 50), 0)
        XCTAssertEqual(WrongCodeWait.remaining(waitMs: 0, startWall: 0, startMono: 0, sameBoot: true, nowWall: 5, nowMono: 5), 0)
    }

    func testTheCountdownLine() {
        XCTAssertEqual(WrongCodeWait.say(580_000), "9 min 40 s")
        XCTAssertEqual(WrongCodeWait.say(3_900_000), "1 h 5 min")
        XCTAssertEqual(WrongCodeWait.say(12 * 3_600_000), "12 h")
        XCTAssertEqual(WrongCodeWait.say(86_400_000), "1 day")
        XCTAssertEqual(WrongCodeWait.say(3650 * 86_400_000), "10 years")
        XCTAssertEqual(WrongCodeWait.say(0), "a moment")
    }

    // MARK: the timeout

    func testTheTimeoutIsTypedAsMinutesOrUnits() {
        XCTAssertEqual(EntryTimeout.parse("90"), .ok(90))
        XCTAssertEqual(EntryTimeout.parse("2d4h5m"), .ok(2 * 1440 + 4 * 60 + 5))
        XCTAssertEqual(EntryTimeout.parse(" 1W "), .ok(10_080))
        XCTAssertEqual(EntryTimeout.parse("2H 30M"), .ok(150))
        XCTAssertEqual(EntryTimeout.parse("4w"), .ok(40_320), "exactly the maximum")
        if case .bad(let why) = EntryTimeout.parse("5w") { XCTAssertTrue(why.hasPrefix("That is too long. The most is 4 weeks.")) } else { XCTFail() }
        if case .bad = EntryTimeout.parse("") {} else { XCTFail() }
        if case .bad(let why) = EntryTimeout.parse("0") { XCTAssertEqual(why, "At least 1 minute.") } else { XCTFail() }
        if case .bad(let why) = EntryTimeout.parse("2d2d") { XCTAssertEqual(why, "Each unit only once, for example 2d4h5m.") } else { XCTFail() }
        for bad in ["d", "1x", "h5", "1d4", "abc", "1.5h", "-5"] {
            if case .bad = EntryTimeout.parse(bad) {} else { XCTFail("\(bad) should not parse") }
        }
        // a lower maximum from the realm
        if case .bad = EntryTimeout.parse("2h", maxMinutes: 60) {} else { XCTFail() }
        XCTAssertEqual(EntryTimeout.parse("1h", maxMinutes: 60), .ok(60))
        XCTAssertEqual(EntryTimeout.say(20_160), "2 weeks")
        XCTAssertEqual(EntryTimeout.say(90), "1 h 30 min")
    }

    func testTheTimeoutInForceAndWhenItAsks() {
        XCTAssertEqual(EntryTimeout.effective(own: nil, defaultMinutes: 15, maxMinutes: 40_320), 15)
        XCTAssertEqual(EntryTimeout.effective(own: 90, defaultMinutes: 15, maxMinutes: 40_320), 90)
        XCTAssertEqual(EntryTimeout.effective(own: 99_999, defaultMinutes: 15, maxMinutes: 40_320), 40_320, "kept within the realm's maximum")
        XCTAssertFalse(EntryTimeout.shouldAsk(awayMs: 14 * 60_000, timeoutMinutes: 15))
        XCTAssertTrue(EntryTimeout.shouldAsk(awayMs: 15 * 60_000, timeoutMinutes: 15))
    }

    func testTheRealmsNumbersAndTheirFallbacks() throws {
        let with = try JSONCoding.decoder.decode(Account.self, from: Data(#"{"email":"a@b.c","realm_name":"MailMasker","app":{"entry_code":{"default_timeout_minutes":30,"max_timeout_minutes":1440}},"vault":{"available":true,"available_until":null,"enrolled":false}}"#.utf8))
        XCTAssertEqual(with.realmName, "MailMasker")
        XCTAssertEqual(with.app?.entryCode?.effectiveDefault, 30)
        XCTAssertEqual(with.app?.entryCode?.effectiveMax, 1440)
        XCTAssertTrue(with.vault?.available ?? false)
        XCTAssertFalse(with.vault?.enrolled ?? true)
        let without = try JSONCoding.decoder.decode(Account.self, from: Data(#"{"email":"a@b.c","app":{"connect_url":"x"}}"#.utf8))
        XCTAssertNil(without.realmName)
        XCTAssertEqual(without.app?.entryCode?.effectiveDefault ?? EntryCodeRules().effectiveDefault, 15)
        XCTAssertEqual(EntryCodeRules().effectiveMax, 40_320)
        // a default above the maximum is cut to it
        XCTAssertEqual(EntryCodeRules(defaultTimeoutMinutes: 500, maxTimeoutMinutes: 60).effectiveDefault, 60)
    }

    // MARK: the vault

    private func vault(_ clock: TestClock = TestClock(), _ storage: MemoryEntryStorage = MemoryEntryStorage()) -> (EntryVault, TestClock, MemoryEntryStorage) {
        (EntryVault(storage: storage, clock: clock), clock, storage)
    }

    func testAllFourKindsOpenWithTheRightCodeOnly() {
        let (v, _, _) = vault()
        XCTAssertFalse(v.hasCode)
        XCTAssertEqual(v.check(kind: .text, text: "x", picks: []), .noCode)
        for (k, text, picks) in [(EntryKind.text, "open sesame", [String]()), (.animals, "", ["dog", "cat", "owl", "frog"]),
                                  (.cars, "", ["car", "bus", "bus", "rocket"]), (.foods, "", ["pizza", "taco", "taco", "cake", "apple"])] {
            XCTAssertTrue(v.set(kind: k, text: text, picks: picks))
            XCTAssertTrue(v.hasCode); XCTAssertEqual(v.kind, k)
            XCTAssertEqual(v.check(kind: k, text: text, picks: picks), .opened, "\(k)")
            // another try of the same length fails; another kind fails
            XCTAssertEqual(v.check(kind: k, text: k.pictures ? "" : "open sesamE", picks: k.pictures ? picks.reversed() : []), .wrong(triesLeft: 1, waitMs: 0), "\(k)")
            XCTAssertEqual(v.check(kind: k == .text ? .animals : .text, text: text, picks: picks), .wrong(triesLeft: 0, waitMs: 0))
            v.clear()
        }
    }

    func testTheThirdWrongTryWaitsTenMinutesAndTheNextOnesLonger() {
        let (v, c, _) = vault()
        v.set(kind: .text, text: "secret!", picks: [])
        XCTAssertEqual(v.check(kind: .text, text: "no1", picks: []), .wrong(triesLeft: 1, waitMs: 0))
        XCTAssertEqual(v.check(kind: .text, text: "no2", picks: []), .wrong(triesLeft: 0, waitMs: 0))
        XCTAssertEqual(v.check(kind: .text, text: "no3", picks: []), .wrong(triesLeft: 0, waitMs: 600_000))
        // while waiting, even the right code is refused and a try does not count again
        c.advance(60_000)
        XCTAssertEqual(v.check(kind: .text, text: "secret!", picks: []), .waiting(remainingMs: 540_000))
        XCTAssertEqual(v.failures, 3)
        c.advance(540_000)
        XCTAssertEqual(v.check(kind: .text, text: "no4", picks: []), .wrong(triesLeft: 0, waitMs: 3_600_000))
        c.advance(3_600_000)
        XCTAssertEqual(v.check(kind: .text, text: "no5", picks: []), .wrong(triesLeft: 0, waitMs: 12 * 3_600_000))
        c.advance(12 * 3_600_000)
        // a right code starts the count again
        XCTAssertEqual(v.check(kind: .text, text: "secret!", picks: []), .opened)
        XCTAssertEqual(v.failures, 0)
        XCTAssertEqual(v.check(kind: .text, text: "no", picks: []), .wrong(triesLeft: 1, waitMs: 0))
    }

    func testTheWaitSurvivesARestartOfTheApp() {
        let c = TestClock(); let s = MemoryEntryStorage()
        var v = EntryVault(storage: s, clock: c)
        v.set(kind: .animals, text: "", picks: ["dog", "cat", "owl", "frog"])
        for _ in 0..<3 { _ = v.check(kind: .animals, text: "", picks: ["frog", "owl", "cat", "dog"]) }
        v = EntryVault(storage: s, clock: c)              // the app was killed and opened again
        XCTAssertEqual(v.check(kind: .animals, text: "", picks: ["dog", "cat", "owl", "frog"]), .waiting(remainingMs: 600_000))
        XCTAssertTrue(v.hasCode)
        XCTAssertEqual(v.kind, .animals)
    }

    func testAClockSetBackDoesNotShortenTheWaitAndARestartFallsBackToTheWallClock() {
        let (v, c, _) = vault()
        v.set(kind: .text, text: "secret!", picks: [])
        for _ in 0..<3 { _ = v.check(kind: .text, text: "no", picks: []) }
        c.monoMs += 300_000; c.wallMs -= 86_400_000
        XCTAssertEqual(v.remainingMs(), 300_000)
        // a restart of the phone: the monotonic clock starts over, only the wall clock is left
        c.bootId = "boot-2"; c.monoMs = 10; c.wallMs += 86_400_000 + 200_000
        XCTAssertEqual(v.remainingMs(), 400_000)
    }

    func testTheOfferTheTimeoutAndTheReset() {
        let (v, _, s) = vault()
        XCTAssertFalse(v.offerAnswered)
        v.answerOffer()
        XCTAssertTrue(v.offerAnswered)
        XCTAssertFalse(v.hasCode, "Not now leaves no code")
        v.timeoutMinutes = 90
        XCTAssertEqual(v.timeoutMinutes, 90)
        v.set(kind: .text, text: "secret!", picks: [])
        XCTAssertNotNil(s.data)
        v.reset()
        XCTAssertFalse(v.hasCode); XCTAssertFalse(v.offerAnswered); XCTAssertNil(v.timeoutMinutes)
        XCTAssertNil(s.data, "the last account signed out: nothing is kept")
    }

    func testTheCodeItselfIsNeverStored() throws {
        let (v, _, s) = vault()
        v.set(kind: .text, text: "hunter2-hunter2", picks: [])
        let raw = String(decoding: try XCTUnwrap(s.data), as: UTF8.self)
        XCTAssertFalse(raw.contains("hunter2"))
        v.set(kind: .foods, text: "", picks: ["pizza", "taco", "cake", "apple"])
        XCTAssertFalse(String(decoding: try XCTUnwrap(s.data), as: UTF8.self).contains("pizza"))
    }

    func testTheLockedNotificationSaysOnlyThatMailCame() {
        XCTAssertEqual(EntryNotice.title, "New mail")
        XCTAssertEqual(EntryNotice.body(count: 1), "")
        XCTAssertEqual(EntryNotice.body(count: 3), "3 new messages")
        XCTAssertFalse(EntryNotice.mayShowText(locked: true))
        XCTAssertTrue(EntryNotice.mayShowText(locked: false))
    }

    func testForceLoginAddsPromptLogin() throws {
        let suite = try Suite.of("example.org")
        let meta = OAuthMetadata(issuer: "https://login.example.org", authorizationEndpoint: "https://login.example.org/oauth/authorize", tokenEndpoint: "https://login.example.org/oauth/token")
        func url(_ force: Bool) -> String {
            AuthorizationRequest(oauth: meta, suite: suite, clientId: "c", redirectUri: "x:/cb", loginHint: "a@example.org", forceLogin: force).url.absoluteString
        }
        XCTAssertFalse(url(false).contains("prompt="))
        XCTAssertTrue(url(true).contains("prompt=login"))
        XCTAssertTrue(url(true).contains("login_hint=") && url(true).contains("code_challenge_method=S256"), "the rest of the request is the same")
    }
}
