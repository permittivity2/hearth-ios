import XCTest
import HearthAPI
@testable import HearthChatKit

// 0.13.0: chat's logic in plain Swift -- the dropped-connection rule (with a fake clock), the sync loop's order (with
// a fake relay and a fake core), the locked background check, the passcode screens' steps. The crypto is the core's
// and is proven by its own Swift scenario (hearth-chat-core tests/swift) and by the app's UI tests.

// MARK: fakes

/// A clock whose time moves only when the test says (`advance`): a sleeper wakes when its deadline is passed.
final class FakeClock: LiveClock, @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_800_000_000)
    private var sleepers: [(id: UUID, at: Date, c: CheckedContinuation<Void, Error>)] = []
    private(set) var sleeps: [Double] = []
    var jitter = 0.5
    func now() -> Date { lock.withLock { t } }
    func advance(_ s: Double) {
        let due: [CheckedContinuation<Void, Error>] = lock.withLock {
            t = t.addingTimeInterval(s)
            let ready = sleepers.filter { $0.at <= t }
            sleepers.removeAll { $0.at <= t }
            return ready.map(\.c)
        }
        due.forEach { $0.resume() }
    }
    func sleep(_ seconds: Double) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                sleeps.append(seconds)
                if Task.isCancelled { lock.unlock(); c.resume(throwing: CancellationError()); return }
                sleepers.append((id, t.addingTimeInterval(seconds), c))
                lock.unlock()
            }
        } onCancel: {
            let c: CheckedContinuation<Void, Error>? = lock.withLock {
                guard let i = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: i).c
            }
            c?.resume(throwing: CancellationError())
        }
    }
    func random() -> Double { jitter }
    var recorded: [Double] { lock.withLock { sleeps } }
    var waiting: Int { lock.withLock { sleepers.count } }
}

final class FakeSocket: LiveSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [String] = []
    private var waiter: CheckedContinuation<String, Error>?
    private(set) var closedCode: Int?
    init(frames: [String] = []) { queue = frames }
    func push(_ f: String) {
        lock.lock()
        if let w = waiter { waiter = nil; lock.unlock(); w.resume(returning: f) } else { queue.append(f); lock.unlock() }
    }
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            if !queue.isEmpty { let f = queue.removeFirst(); lock.unlock(); c.resume(returning: f) }
            else if let code = closedCode { lock.unlock(); c.resume(throwing: LiveClosed(code: code)) }
            else { waiter = c; lock.unlock() }
        }
    }
    func close() { close(code: 1000) }
    func close(code: Int) {
        lock.lock()
        if closedCode == nil { closedCode = code }
        let w = waiter; waiter = nil
        let c = closedCode!
        lock.unlock()
        w?.resume(throwing: LiveClosed(code: c))
    }
}

final class FakeDriver: LiveDriver, @unchecked Sendable {
    private let lock = NSLock()
    var sockets: [() throws -> FakeSocket] = []
    private(set) var opened: [FakeSocket] = []
    private(set) var catchUps = 0
    private(set) var polls = 0
    private(set) var frames: [String] = []
    private(set) var states: [LivePolicy.State] = []
    private(set) var refusals: [Int] = []
    var pollError: Error?
    func openSocket() async throws -> any LiveSocket {
        let make: (() throws -> FakeSocket)? = lock.withLock { sockets.isEmpty ? nil : sockets.removeFirst() }
        guard let make else { throw URLError(.cannotConnectToHost) }
        let s = try make()
        lock.withLock { opened.append(s) }
        return s
    }
    func catchUp() async throws { lock.withLock { catchUps += 1 } }
    func longPoll() async throws {
        lock.withLock { polls += 1 }
        if let e = pollError { throw e }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
    func ingestFrame(_ text: String) async throws { lock.withLock { frames.append(text) } }
    func stateChanged(_ state: LivePolicy.State) async { lock.withLock { states.append(state) } }
    func refused(_ status: Int) async { lock.withLock { refusals.append(status) } }
    var openCount: Int { lock.withLock { opened.count } }
    var pollCount: Int { lock.withLock { polls } }
    var frameCount: Int { lock.withLock { frames.count } }
}

/// Waits (real time, bounded) until `cond` holds.
func eventually(_ seconds: Double = 3, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if cond() { return true }; try? await Task.sleep(nanoseconds: 5_000_000) }
    return cond()
}

/// The relay as the sync loop sees it: canned answers, every call recorded in order.
final class FakeRelay: ChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    var pages: [String] = []
    var identities: [String: String] = [:]
    var devicesAnswer: String?
    private(set) var deleted: [String] = []
    private(set) var calls: [String] = []
    private(set) var acked: [String] = []
    func call(_ method: String, _ path: String, query: [URLQueryItem], body: String?, device: String?, timeout: TimeInterval?) async throws -> String {
        let since = query.first { $0.name == "since" }?.value ?? ""
        lock.withLock { calls.append("\(method) \(path)\(path == "/changes" || path == "/wait" ? "?since=\(since)" : "")") }
        if device == nil { throw APIError(status: 400, message: "X-Hearth-Device names the device") }
        switch (method, path) {
        case ("GET", "/changes"), ("GET", "/wait"):
            return lock.withLock { pages.isEmpty ? #"{"items":[],"cursor":"\#(since)","more":false}"# : pages.removeFirst() }
        case ("GET", "/devices"):
            guard let d = devicesAnswer else { throw APIError(status: 503, message: "chat is not open on this realm yet") }
            return d
        case ("POST", "/ack"):
            let c = RelayJSON.object(body ?? "")["cursor"] as? String ?? ""
            lock.withLock { acked.append(c) }
            return #"{"acked":"\#(c)"}"#
        default:
            if method == "DELETE", path.hasPrefix("/devices/") {
                lock.withLock { deleted.append(String(path.dropFirst("/devices/".count))) }
                return #"{"revoked_at":"2026-12-31T19:00:00Z"}"#
            }
            if path.hasPrefix("/identity/") {
                let a = String(path.dropFirst("/identity/".count)).removingPercentEncoding ?? ""
                if let i = identities[a] { return i }
                throw APIError(status: 404, message: "no chat identity for that address")
            }
            throw APIError(status: 404, message: "no such ability")
        }
    }
    var log: [String] { lock.withLock { calls } }
}

final class FakeCore: ChatSyncCore, @unchecked Sendable {
    private let lock = NSLock()
    var cur = ""
    var locked = false
    var needs: [String] = []
    private(set) var events: [String] = []
    private(set) var ingested: [[String]] = []
    func cursor() async -> String { lock.withLock { cur } }
    func ingest(_ pageJSON: String) async throws -> IngestOutcome {
        if locked { throw NSError(domain: "locked", code: 1) }
        let seqs = ((RelayJSON.object(pageJSON)["items"] as? [[String: Any]]) ?? []).compactMap { $0["seq"] as? String }
        lock.withLock { ingested.append(seqs); events.append("ingest \(seqs.joined(separator: ","))") }
        let n = lock.withLock { needs }
        lock.withLock { needs = [] }
        return IngestOutcome(listsNeeded: n)
    }
    func trust(_ address: String, answer: String?) async throws { lock.withLock { events.append("trust \(address) \(answer == nil ? "none" : "list")") } }
    func commit(cursor: String) async throws { lock.withLock { cur = cursor; events.append("commit \(cursor)") } }
    func afterAck() async throws { lock.withLock { events.append("afterAck") } }
    var log: [String] { lock.withLock { events } }
}

func page(_ seqs: [Int], cursor: Int? = nil, more: Bool = false) -> String {
    let items = seqs.map { #"{"seq":"c1.\#($0)","kind":"app","group_id":"g1","body":"AAAA","sender_device":"d2","epoch":1}"# }.joined(separator: ",")
    let c = cursor ?? seqs.last ?? 0
    return #"{"items":[\#(items)],"cursor":"c1.\#(c)","more":\#(more)}"#
}

// MARK: the rule for dropped connections

final class LivePolicyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testBackoffDoublesToSixtyWithJitterAndResetsOnOpen() {
        var p = LivePolicy()
        p.socketOpened(at: t0)
        var waits: [Double] = []
        for _ in 0..<9 {
            p.socketOpened(at: t0)           // each socket opened, then dropped: never the long poll
            guard case .retry(let d) = p.dropped(at: t0, random: 0.5) else { return XCTFail("went to the long poll") }
            waits.append(d)
            // the next socket opens -- then the backoff is 1 again; simulate failures without opening instead:
        }
        XCTAssertEqual(waits, Array(repeating: 1, count: 9), "a socket that opened resets the backoff to 1 s")
        var q = LivePolicy()
        var seq: [Double] = []
        for _ in 0..<8 { seq.append(q.nextDelay(random: 0.5)) }
        XCTAssertEqual(seq, [1, 2, 4, 8, 16, 32, 60, 60], "1, 2, 4 ... 60 s")
        var j = LivePolicy()
        XCTAssertEqual(j.nextDelay(random: 0), 0.5, "jitter: x0.5 at least")
        XCTAssertEqual(j.nextDelay(random: 0.999), 2 * 1.499, accuracy: 0.001, "and below x1.5")
    }

    func testWatchdogAfterSixtySecondsOfSilence() {
        var p = LivePolicy()
        p.socketOpened(at: t0)
        XCTAssertFalse(p.watchdogDue(at: t0.addingTimeInterval(59)))
        p.frame(at: t0.addingTimeInterval(25))          // a heartbeat
        XCTAssertFalse(p.watchdogDue(at: t0.addingTimeInterval(84)))
        XCTAssertTrue(p.watchdogDue(at: t0.addingTimeInterval(85)), "60 s after the last frame of any kind")
        _ = p.nextDelay(random: 0.5); _ = p.nextDelay(random: 0.5)
        p.watchdogFired()
        XCTAssertEqual(p.backoff, 1, "the watchdog reconnects at once: backoff back to 1 s")
        XCTAssertFalse(p.opened)
    }

    func testTwoSocketsThatNeverOpenSwitchToTheLongPollForFiveMinutes() {
        var p = LivePolicy()
        XCTAssertEqual(p.dropped(at: t0, random: 0.5), .retry(after: 1))
        XCTAssertEqual(p.dropped(at: t0, random: 0.5), .poll)
        XCTAssertTrue(p.polling(at: t0.addingTimeInterval(299)))
        XCTAssertFalse(p.polling(at: t0.addingTimeInterval(300)), "after five minutes the socket is tried again")
        XCTAssertEqual(p.socketFailures, 0)
    }

    func testWakeKeepsAFreshSocketAndReopensAStaleOne() {
        var p = LivePolicy()
        p.socketOpened(at: t0)
        XCTAssertEqual(p.wake(at: t0.addingTimeInterval(29)), .keepSocket, "a socket that spoke in the last 30 s is kept")
        XCTAssertEqual(p.wake(at: t0.addingTimeInterval(31)), .reconnectNow)
        var q = LivePolicy()
        _ = q.dropped(at: t0, random: 0.5); _ = q.dropped(at: t0, random: 0.5)
        _ = q.nextDelay(random: 0.5)
        XCTAssertEqual(q.wake(at: t0.addingTimeInterval(10)), .repoll, "in the fallback the long poll is asked again")
        XCTAssertEqual(q.backoff, 1, "a wake resets the backoff")
    }

    func testRetryAfterStretchesTheWait() {
        var p = LivePolicy()
        p.socketOpened(at: t0)
        XCTAssertEqual(p.dropped(at: t0, random: 0.5, retryAfter: 20), .retry(after: 20))
    }
}

final class LiveConnectionTests: XCTestCase {
    func testTheWatchdogClosesASilentSocketAndReopensAtOnce() async {
        let clock = FakeClock()
        let driver = FakeDriver()
        let quiet = FakeSocket()
        let second = FakeSocket(frames: [#"{"type":"hello","cursor":"c1.0","heartbeat":25}"#])
        driver.sockets = [{ quiet }, { second }, { FakeSocket() }]
        let live = LiveConnection(driver: driver, clock: clock)
        await live.start()
        _ = await eventually { driver.openCount == 1 && clock.waiting == 1 }
        clock.advance(59)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(driver.openCount, 1, "59 s of silence: still the first socket")
        XCTAssertNil(quiet.closedCode)
        clock.advance(1)
        let ok = await eventually { driver.openCount >= 2 }
        await live.stop()
        XCTAssertTrue(ok, "a second socket was opened")
        XCTAssertEqual(quiet.closedCode, 1000, "the silent socket was closed by the app")
        XCTAssertEqual(clock.recorded.first, 60, "after 60 s without a frame")
        XCTAssertEqual(clock.recorded.filter { $0 != 60 }, [], "no backoff wait between the watchdog and the next socket")
        XCTAssertGreaterThanOrEqual(driver.catchUps, 1, "the connection caught up first")
    }

    func testItemsFramesReachTheDriverAndHeartbeatsKeepTheSocket() async {
        let clock = FakeClock()
        let driver = FakeDriver()
        let s = FakeSocket(frames: [#"{"type":"hello","cursor":"c1.0"}"#, #"{"type":"heartbeat"}"#, #"{"type":"items","items":[],"cursor":"c1.3","more":false}"#])
        driver.sockets = [{ s }]
        let live = LiveConnection(driver: driver, clock: clock)
        await live.start()
        let ok = await eventually { driver.frameCount == 1 }
        let state = await live.state
        await live.stop()
        XCTAssertTrue(ok)
        XCTAssertEqual(state, .live)
    }

    func testTheRelayRemovingTheDeviceStopsTheConnection() async {
        let clock = FakeClock()
        let driver = FakeDriver()
        let s = FakeSocket()
        driver.sockets = [{ s }]
        let live = LiveConnection(driver: driver, clock: clock)
        await live.start()
        _ = await eventually { driver.openCount == 1 }
        s.close(code: 4403)
        let ok = await eventually { driver.refusals == [403] }
        let running = await live.running
        XCTAssertTrue(ok, "4403: the device was removed")
        XCTAssertFalse(running, "no retry after a refusal")
    }

    func testSocketsThatNeverOpenFallBackToTheLongPoll() async {
        let clock = FakeClock()
        let driver = FakeDriver()
        driver.sockets = []    // every open fails
        let live = LiveConnection(driver: driver, clock: clock)
        await live.start()
        let ok = await eventually { clock.advance(1); return driver.pollCount >= 2 }
        await live.stop()
        XCTAssertTrue(ok, "the long poll carries the messages")
        XCTAssertEqual(driver.openCount, 0)
        XCTAssertTrue(driver.states.contains(.polling))
    }

    func testWakeReconnectsAStaleSocketAtOnce() async {
        let clock = FakeClock()
        let driver = FakeDriver()
        let first = FakeSocket(frames: [#"{"type":"hello"}"#])
        driver.sockets = [{ first }, { FakeSocket() }]
        let live = LiveConnection(driver: driver, clock: clock)
        await live.start()
        _ = await eventually { driver.openCount == 1 && driver.states.last == .live }
        clock.advance(45)                    // the phone slept: the socket spoke 45 s ago
        await live.wake()
        let ok = await eventually { driver.openCount == 2 }
        await live.stop()
        XCTAssertTrue(ok, "a wake reopens without the backoff")
        XCTAssertEqual(first.closedCode, 1000)
        XCTAssertGreaterThanOrEqual(driver.catchUps, 2, "and catches up with one plain poll")
    }
}

// MARK: the sync loop

final class ChatSyncTests: XCTestCase {
    func testPagesAreTakenInWrittenThenAckedInThatOrder() async throws {
        let relay = FakeRelay()
        relay.pages = [page([3, 4], more: true), page([7])]
        relay.identities["bob@example.net"] = #"{"address":"bob@example.net","identity_key":"x","device_list":"y"}"#
        let core = FakeCore()
        core.needs = ["bob@example.net", "nobody@example.net"]
        let n = try await ChatSync(relay: relay, device: "d1", core: core).run()
        XCTAssertEqual(n, 3)
        XCTAssertEqual(core.log, ["ingest c1.3,c1.4", "trust bob@example.net list", "trust nobody@example.net none", "commit c1.4", "afterAck", "ingest c1.7", "commit c1.7", "afterAck"])
        XCTAssertEqual(relay.acked, ["c1.4", "c1.7"])
        // every ack came after the commit of its page
        let calls = relay.log
        XCTAssertEqual(calls.filter { $0.hasPrefix("GET /changes") }, ["GET /changes?since=", "GET /changes?since=c1.4"])
    }

    func testItemsSeenAlreadyAreNotTakenInTwice() async throws {
        let relay = FakeRelay()
        let core = FakeCore()
        core.cur = "c1.5"
        let sync = ChatSync(relay: relay, device: "d1", core: core)
        let (n, _) = try await sync.take(page([4, 5, 6]))
        XCTAssertEqual(n, 1)
        XCTAssertEqual(core.ingested, [["c1.6"]], "a socket frame and a poll racing: only the new item")
        let (m, _) = try await sync.take(page([5, 6]))
        XCTAssertEqual(m, 0)
        XCTAssertEqual(relay.acked, ["c1.6"], "nothing new: no ack")
    }

    func testALockedStoreTakesNothingInAndAcksNothing() async {
        let relay = FakeRelay()
        relay.pages = [page([9])]
        let core = FakeCore()
        core.locked = true
        do { try await ChatSync(relay: relay, device: "d1", core: core).run(); XCTFail("a locked store takes nothing in") } catch {}
        XCTAssertEqual(relay.acked, [], "never an ack for what was not written")
        XCTAssertEqual(core.cur, "", "the cursor did not move")
    }

    func testAnEmptyPageMovesTheCursorForwardOnly() async throws {
        let relay = FakeRelay()
        let core = FakeCore()
        core.cur = "c1.10"
        let sync = ChatSync(relay: relay, device: "d1", core: core)
        _ = try await sync.take(#"{"items":[],"cursor":"c1.12","more":false}"#)
        XCTAssertEqual(core.cur, "c1.12")
        _ = try await sync.take(#"{"items":[],"cursor":"c1.3","more":false}"#)
        XCTAssertEqual(core.cur, "c1.12", "never backwards")
    }

    func testTheLockedBackgroundCheckCountsWithoutAckOrCursor() async throws {
        let relay = FakeRelay()
        relay.pages = [page([11, 12]), page([11, 12]), page([11, 12, 13])]
        let check = LockedCheck(relay: relay)
        var hint = LockedCheck.Hint(device: "d1", cursor: "c1.10")
        var r = try await check.run(hint)
        XCTAssertEqual(r.waiting, 2)
        XCTAssertTrue(r.notify, "one notification for the new batch")
        hint = r.hint
        r = try await check.run(hint)
        XCTAssertFalse(r.notify, "not again for the same items")
        r = try await check.run(r.hint)
        XCTAssertTrue(r.notify, "again when something newer came")
        XCTAssertEqual(r.hint.cursor, "c1.10", "the cursor is not moved while locked")
        XCTAssertEqual(relay.acked, [], "no ack while locked")
        XCTAssertFalse(relay.log.contains { $0.hasPrefix("POST") })
    }
}

// MARK: the passcode screens, records, words

final class ChatPasscodeTests: XCTestCase {
    let limits = PasscodeLimits(minPin: 6, minPassphrase: 12, minAnimals: 7, maxAnimals: 10)

    func testPinFlowWithAMismatchThenAMatch() {
        var s = PasscodeSetup(kind: .pin, limits: limits)
        s.edit { $0.text = "12345" }
        s.next()
        XCTAssertEqual(s.error, "A PIN has at least 6 digits.")
        s.edit { $0.text = "12a456" }
        s.next()
        XCTAssertEqual(s.error, "A PIN is digits only.")
        s.edit { $0.text = "402917" }
        s.next()
        XCTAssertEqual(s.step, .confirm)
        s.edit { $0.text = "402918" }
        s.next()
        XCTAssertEqual(s.error, "The two PINs are not the same.")
        XCTAssertEqual(s.second.text, "", "the second entry is cleared")
        s.edit { $0.text = "402917" }
        s.next()
        XCTAssertEqual(s.step, .ready)
        s.wipe()
        XCTAssertTrue(s.first.isEmpty && s.second.isEmpty)
    }

    func testPassphraseMinimum() {
        var s = PasscodeSetup(kind: .passphrase, limits: limits)
        s.edit { $0.text = "short words" }
        s.next()
        XCTAssertEqual(s.error, "A passphrase has at least 12 characters.")
        s.edit { $0.text = "correct horse battery" }
        s.next()
        XCTAssertEqual(s.step, .confirm)
    }

    func testAnimalsInOrderNoRepeatsSevenToTen() {
        var p = AnimalPicks(max: 10)
        XCTAssertTrue(p.pick(3))
        XCTAssertFalse(p.pick(3), "no repeats")
        for a in [0, 1, 2, 4, 5, 6, 7, 8, 9] { XCTAssertTrue(p.pick(a)) }
        XCTAssertFalse(p.pick(10), "ten at most")
        XCTAssertEqual(p.picks.first, 3)
        XCTAssertEqual(p.position(of: 0), 2)
        XCTAssertEqual(p.bytes, Data([3, 0, 1, 2, 4, 5, 6, 7, 8, 9]))
        var s = PasscodeSetup(kind: .animals, limits: limits)
        for a in [5, 1, 9, 23, 0, 12] { s.edit { _ = $0.animals.pick(a) } }
        s.next()
        XCTAssertEqual(s.error, "Pick at least 7 animals, in an order you will remember.")
        s.edit { _ = $0.animals.pick(17) }
        s.next()
        XCTAssertEqual(s.step, .confirm)
        for a in [5, 1, 9, 23, 0, 17, 12] { s.edit { _ = $0.animals.pick(a) } }   // same animals, another order
        s.next()
        XCTAssertEqual(s.error, "The second pick was not the same animals in the same order. Pick them again.")
        for a in [5, 1, 9, 23, 0, 12, 17] { s.edit { _ = $0.animals.pick(a) } }
        s.next()
        XCTAssertEqual(s.step, .ready)
    }

    func testTheGridIsAPermutationAndChangesBetweenShuffles() {
        var seen = Set<[Int]>()
        for _ in 0..<20 {
            let o = Animals.shuffled()
            XCTAssertEqual(o.sorted(), Array(0..<24))
            seen.insert(o)
        }
        XCTAssertGreaterThan(seen.count, 15, "shuffled every time")
        XCTAssertEqual(Animals.names.count, 24)
        XCTAssertEqual(Animals.label("water-buffalo"), "Water buffalo")
        XCTAssertEqual(Animals.label("camel-spider"), "Camel spider")
    }

    func testStrengthAndWaitWords() {
        XCTAssertEqual(PasscodeStrength.word(bits: 19.9), "weak")
        XCTAssertEqual(PasscodeStrength.word(bits: 25), "fair")
        XCTAssertEqual(PasscodeStrength.word(bits: 30.7), "good")
        XCTAssertEqual(PasscodeStrength.word(bits: 42.7), "good")
        XCTAssertEqual(PasscodeStrength.word(bits: 45), "strong")
        XCTAssertEqual(PasscodeStrength.line(bits: 30.7), "Strength: good (about 31 bits).")
        XCTAssertEqual(WaitWords.duration(ms: 30_000), "30 seconds")
        XCTAssertEqual(WaitWords.duration(ms: 60_000), "1 minute")
        XCTAssertEqual(WaitWords.duration(ms: 300_001), "6 minutes")
        XCTAssertEqual(WaitWords.duration(ms: 3_600_000), "1 hour")
    }

    func testRecordsAndWords() {
        XCTAssertEqual(ChatRecords.messageKey(ts: 1_767_000_000_123.7, id: "m1"), "001767000000123:m1")
        XCTAssertLessThan(ChatRecords.messageKey(ts: 99, id: "z"), ChatRecords.messageKey(ts: 100, id: "a"))
        let c = ChatRecords.clean("Bob@Example.net, cat@example.net\nme@example.net bob@example.net", me: "ME@example.net")
        XCTAssertEqual(c.addresses, ["bob@example.net", "cat@example.net"])
        XCTAssertNil(c.problem)
        XCTAssertEqual(ChatRecords.clean("bob", me: "me@x.y").problem, "bob is not an address.")
        XCTAssertEqual(ChatRecords.title(name: "", people: ["me@x.y", "b@x.y", "c@x.y"], me: "me@x.y"), "b@x.y, c@x.y")
        XCTAssertEqual(ChatRecords.title(name: "Lunch crew", people: [], me: "me@x.y"), "Lunch crew")
        XCTAssertEqual(ChatRecords.title(name: "", people: ["me@x.y"], me: "me@x.y"), "Only you")
        let n = "12345 67890 12345 67890 12345 67890 12345 67890 12345 67890 12345 67890"
        XCTAssertEqual(ChatRecords.safetyGroups(n).count, 12)
        XCTAssertEqual(ChatRecords.safetyQR(n).count, 66)
        XCTAssertTrue(ChatRecords.unreachable(["a@b.c"]).hasPrefix("a@b.c: no one there can be reached by chat."))
        let st = ChatSettings(json: #"{"who_may_start":"contacts_or_chatted","message_requests":false}"#)
        XCTAssertEqual(st.whoMayStart, .known)
        XCTAssertFalse(st.messageRequests)
        XCTAssertEqual(st.body(who: .anyone, requests: nil), #"{"who_may_start":"anyone_in_realm"}"#, "the relay's own words back")
        XCTAssertEqual(ChatSettings(json: #"{"who_may_start":"anyone"}"#).body(who: .known, requests: true), #"{"message_requests":true,"who_may_start":"known"}"#)
        XCTAssertTrue(ChatLookup(json: #"{"address":"a@b.c","exists":true,"accepts":true,"has_identity":true}"#).reachable)
        XCTAssertFalse(ChatLookup(json: #"{"address":"a@b.c","exists":true,"accepts":false,"has_identity":true}"#).reachable)
        XCTAssertFalse(ChatLookup(json: #"{"exists":true,"accepts":true,"has_identity":true,"available":false}"#).reachable)
        XCTAssertEqual(AlphaPage.risks.count, 5)
        // an address in a relay path: encoded once, by the URL (0.13.0's first live run sent %2540 and got 404)
        let u = try! Suite.of("example.net").api("/api/v1/chat/identity/" + RelayJSON.pathComponent("bob@example.net")).absoluteString
        XCTAssertTrue(u.hasSuffix("/api/v1/chat/identity/bob@example.net"), u)
        XCTAssertFalse(u.contains("%25"))
    }
}

// MARK: setting chat up again (hearth-chat-core 0.1.1)

final class ChatStaleTests: XCTestCase {
    /// `chat-devices` as mailmasker.dev's relay answers it (hearthd 0.141.0, keys checked live 2026-12-31; ids made up): `devices`, one
    /// row per device, `revoked_at` once removed.
    static let devicesAnswer = #"{"devices":[{"created_at":"2026-12-31T16:41:41Z","device_id":"yS7b6qCABvlAQU_SXkFOMQ","key_packages":29,"kind":"ios","label":"iPhone","last_seen_at":"2026-12-31T16:50:51Z","revoked_at":null},{"created_at":"2026-12-31T17:02:33Z","current":true,"device_id":"aJPWzX9s9XnFZSoOVDl3Tw","key_packages":30,"kind":"ios","label":"iPhone","last_seen_at":"2026-12-31T17:02:34Z","revoked_at":null},{"created_at":"2026-12-30T09:00:00Z","device_id":"oldWEBdeviceXXXXXXXXXX","key_packages":0,"kind":"web","label":"Firefox","last_seen_at":"2026-12-30T09:10:00Z","revoked_at":"2026-12-30T10:00:00Z"}]}"#

    func testTheCleanupHandsTheAnswerOverAsItCameAndRemovesWhatTheCoreNames() async throws {
        let relay = FakeRelay()
        relay.devicesAnswer = Self.devicesAnswer
        var seen: String?
        let removed = try await StaleCleanup.run(relay: relay, device: "aJPWzX9s9XnFZSoOVDl3Tw") { answer in
            seen = answer
            return ["yS7b6qCABvlAQU_SXkFOMQ", "aJPWzX9s9XnFZSoOVDl3Tw"]   // never this device, even if named
        }
        XCTAssertEqual(seen, Self.devicesAnswer, "the core gets chat-devices unchanged")
        XCTAssertEqual(removed, ["yS7b6qCABvlAQU_SXkFOMQ"])
        XCTAssertEqual(relay.deleted, ["yS7b6qCABvlAQU_SXkFOMQ"])
    }

    func testAFailedCleanupThrowsSoItIsTriedAgain() async {
        let relay = FakeRelay()           // no devices answer: the relay refuses
        do {
            _ = try await StaleCleanup.run(relay: relay, device: "d1") { _ in ["x"] }
            XCTFail("a failure is not swallowed")
        } catch {}
        XCTAssertEqual(relay.deleted, [])
    }

    func testTheDeviceListOfTheRealAnswer() {
        let rows = ChatDeviceRow.list(Self.devicesAnswer, me: "aJPWzX9s9XnFZSoOVDl3Tw")
        XCTAssertEqual(rows.map(\.id), ["yS7b6qCABvlAQU_SXkFOMQ", "aJPWzX9s9XnFZSoOVDl3Tw"], "a removed device is not listed")
        XCTAssertEqual(rows.filter(\.current).map(\.id), ["aJPWzX9s9XnFZSoOVDl3Tw"])
    }

    func testTheWords() {
        let core = "cat@example.net has no current chat device: none of the devices the relay holds for them is on their signed device list (they must set chat up again)"
        XCTAssertEqual(StaleWords.coreReason(core), "cat@example.net has not set chat up again on any current device.")
        XCTAssertNil(StaleWords.coreReason("untrusted device: something else"))
        XCTAssertEqual(StaleWords.leftOut("bob@example.net"), "bob@example.net has an old device that was left out.")
        let claim = #"{"key_packages":[{"address":"bob@example.net","device_id":"BOBnew","key_package":"AAAA","last_resort":false},{"address":"bob@example.net","device_id":"BOBold","key_package":"BBBB","last_resort":false},{"address":"me@example.net","device_id":"ME","key_package":"CCCC","last_resort":false}],"missing":[],"refused":[]}"#
        XCTAssertEqual(StaleWords.addresses(of: ["BOBold"], claim: claim), ["bob@example.net"])
        XCTAssertEqual(StaleWords.skipped(inCommitBody: #"{"epoch":3,"body":"AAAA","added_devices":["X"],"removed_devices":[],"welcomes":[],"skipped_devices":["BOBold"]}"#), ["BOBold"])
        XCTAssertEqual(StaleWords.skipped(inCommitBody: #"{"epoch":3}"#), [])
    }
}

// MARK: review 4 (2026-12-31): identity check, pending removals, the label

final class ChatReviewTests: XCTestCase {
    final class Answers: ChatTransport, @unchecked Sendable {
        var status: Int
        var calls: [String] = []
        init(_ s: Int) { status = s }
        func call(_ method: String, _ path: String, query: [URLQueryItem], body: String?, device: String?, timeout: TimeInterval?) async throws -> String {
            calls.append("\(method) \(path)")
            if status == 0 { throw APIError(status: 0, message: "no connection: offline") }
            if status >= 300 { throw APIError(status: status, message: "the realm answered \(status)") }
            return #"{"address":"me@example.net","identity_key":"x","device_list":"y"}"#
        }
    }

    func testTheIdentityCheckHasThreeAnswers() async {
        let ok = await IdentityCheck.run(relay: Answers(200), address: "me@example.net")
        XCTAssertEqual(ok, .exists)
        let none = await IdentityCheck.run(relay: Answers(404), address: "me@example.net")
        XCTAssertEqual(none, .none, "only a 404 says there is none")
        for s in [0, 500, 502, 503, 401, 403] {
            let r = await IdentityCheck.run(relay: Answers(s), address: "me@example.net")
            if case .unknown = r {} else { XCTFail("\(s) must be unknown, not \(r)") }
        }
    }

    func testPendingRemovalsStayUntilTheRealmAnswers() async {
        let a = PendingRemoval(account: "acct-1", realm: "example.net", device: "OLD1")
        let b = PendingRemoval(account: "acct-1", realm: "example.net", device: "OLD2")
        let c = PendingRemoval(account: "gone", realm: "example.net", device: "OLD3")
        let offline = Answers(0)
        var left = await PendingRemovals.retry([a, b, c]) { $0.account == "gone" ? nil : offline }
        XCTAssertEqual(left, [a, b, c], "offline: everything waits (an account with no client too)")
        let served = Answers(200)
        left = await PendingRemovals.retry([a, b]) { _ in served }
        XCTAssertEqual(left, [])
        XCTAssertEqual(served.calls, ["DELETE /devices/OLD1", "DELETE /devices/OLD2"])
        left = await PendingRemovals.retry([a]) { _ in Answers(404) }
        XCTAssertEqual(left, [], "unknown to the realm: done")
        left = await PendingRemovals.retry([a]) { _ in Answers(503) }
        XCTAssertEqual(left, [a])
    }

    func testTheSuggestedLabelIsAKindNotAModel() {
        XCTAssertEqual(ChatDeviceLabel.suggested(isPad: false), "iPhone")
        XCTAssertEqual(ChatDeviceLabel.suggested(isPad: true), "iPad")
    }
}

// MARK: hearthd 0.144.0's refusals (the relay's real answer shapes, docs/chat.md)

final class ChatRelayWordsTests: XCTestCase {
    func err(_ status: Int, _ body: String) -> APIError { APIError.from(status: status, body: Data(body.utf8)) }

    func testTheIdentityCodeAnswer() {
        let e = err(403, #"{"error":"replacing the chat identity needs a second-factor code","reason":"missing","needs":"code"}"#)
        XCTAssertTrue(RelayWords.needsCode(e))
        XCTAssertEqual(RelayWords.codeReason(e), "missing")
        XCTAssertTrue(RelayWords.codeWords("missing").contains("authenticator app"))
        XCTAssertTrue(RelayWords.codeWords("wrong").hasPrefix("That code is not right."))
        XCTAssertTrue(RelayWords.codeWords("reused").contains("used already"))
        XCTAssertTrue(RelayWords.codeWords("expired").contains("expired"))
        XCTAssertFalse(RelayWords.needsCode(err(403, #"{"error":"not a device of this account"}"#)), "another 403 is no code question")
    }

    func testWaitsAndSizes() {
        let limited = err(429, #"{"error":"a new chat identity once an hour","retry_after":1800}"#)
        XCTAssertEqual(RelayWords.retryAfter(limited), 1800)
        XCTAssertEqual(RelayWords.identityReplaceLimited(limited), "Setting chat up again (a new chat identity) is limited to once an hour on an account without a second factor. Try again in 30 minutes.")
        let quota = err(429, #"{"error":"your messages waiting for their recipients take 64 MB, the most the realm keeps","retry_after":60}"#)
        XCTAssertEqual(RelayWords.say(quota), "your messages waiting for their recipients take 64 MB, the most the realm keeps. Try again in 1 minute.")
        XCTAssertEqual(RelayWords.say(err(429, #"{"error":"too many messages"}"#)), "too many messages. Try again in a moment.")
        XCTAssertEqual(RelayWords.say(err(413, #"{"error":"too large"}"#)), "This message is too large to send (the realm takes 256 KiB at most).")
        XCTAssertEqual(RelayWords.wait(90), "in 2 minutes")
        XCTAssertEqual(RelayWords.wait(7200), "in 2 hours")
    }
}
