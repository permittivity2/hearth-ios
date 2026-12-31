import Foundation
import HearthAPI

/// The rule for dropped connections, the same in the web client, hearth-cli and the Android app (the web client's
/// `src/live.js` and README "Dropped connections"; `docs/chat.md` "The live connection"):
/// - **Watchdog.** The relay sends a frame at least every 25 s. No frame of any kind for **60 s**: the socket is taken
///   as dead (a half-open connection after a sleep, a NAT that forgot it), closed here and opened again **at once**
///   (the backoff back to 1 s), resumed from the cursor.
/// - **Wake.** The network changed (`NWPathMonitor`) or the app came back to the foreground: one plain catch-up
///   (`chat-changes`) and the socket opened again without waiting (a socket that spoke in the last 30 s is kept); in
///   the long-poll fallback the held `chat-wait` is dropped and asked again at once.
/// - **Otherwise** a drop waits 1, 2, 4 ... 60 s with jitter (x0.5 to x1.5); two sockets in a row that never open switch
///   to the long poll for five minutes, then the socket is tried again. A refusal's `retry_after` stretches the wait.
///
/// `LivePolicy` is the bookkeeping, with no clock or network of its own, so it is tested step by step.
public struct LivePolicy: Sendable, Equatable {
    public static let watchdog: TimeInterval = 60
    public static let fresh: TimeInterval = 30
    public static let pollSpell: TimeInterval = 5 * 60
    public static let maxBackoff: Double = 60

    public enum Mode: Sendable, Equatable { case socket, poll(until: Date) }
    public enum State: String, Sendable { case offline, connecting, live, polling, reconnecting }

    public private(set) var backoff: Double = 1
    public private(set) var socketFailures = 0
    public private(set) var mode: Mode = .socket
    public private(set) var lastFrame: Date?
    public private(set) var opened = false

    public init() {}

    /// A socket answered its handshake.
    public mutating func socketOpened(at now: Date) {
        opened = true; socketFailures = 0; backoff = 1; lastFrame = now
    }
    /// Any frame (a heartbeat counts).
    public mutating func frame(at now: Date) { lastFrame = now }
    /// Whether the watchdog fires at `now` (an open socket silent for 60 s).
    public func watchdogDue(at now: Date) -> Bool {
        guard opened, let f = lastFrame else { return false }
        return now.timeIntervalSince(f) >= Self.watchdog
    }
    /// The watchdog fired: reconnect now, the backoff reset.
    public mutating func watchdogFired() { opened = false; backoff = 1 }

    public enum AfterDrop: Sendable, Equatable { case retry(after: Double), poll }

    /// The socket closed (or never opened). `random` in 0..<1 (jitter).
    public mutating func dropped(at now: Date, random: Double, retryAfter: Double? = nil) -> AfterDrop {
        let wasOpen = opened
        opened = false
        if !wasOpen {
            socketFailures += 1
            if socketFailures >= 2 { startPolling(at: now); return .poll }
        }
        if let r = retryAfter, r > backoff { backoff = min(Self.maxBackoff, r) }
        return .retry(after: nextDelay(random: random))
    }

    /// The wait before the next try (and the backoff doubled for the one after).
    public mutating func nextDelay(random: Double) -> Double {
        let d = min(Self.maxBackoff, backoff) * (0.5 + random)
        backoff = min(Self.maxBackoff, backoff * 2)
        return d
    }

    /// A long poll answered: the backoff goes back to 1 s.
    public mutating func pollAnswered() { backoff = 1 }

    public mutating func startPolling(at now: Date) { mode = .poll(until: now.addingTimeInterval(Self.pollSpell)) }

    /// Only the long poll, ever (the made-up suite of the UI tests, which has no WebSocket).
    public mutating func pollAlways() { mode = .poll(until: .distantFuture) }

    /// Whether the long poll is the way now (the five minutes not over).
    public mutating func polling(at now: Date) -> Bool {
        if case .poll(let until) = mode {
            if now < until { return true }
            mode = .socket; socketFailures = 0
        }
        return false
    }

    public enum OnWake: Sendable, Equatable { case keepSocket, reconnectNow, repoll }

    /// The network or the foreground came back.
    public mutating func wake(at now: Date) -> OnWake {
        backoff = 1
        if polling(at: now) { return .repoll }
        if opened, let f = lastFrame, now.timeIntervalSince(f) < Self.fresh { return .keepSocket }
        opened = false
        return .reconnectNow
    }
}

/// The clock the live connection sleeps on (a fake one in the tests).
public protocol LiveClock: Sendable {
    func now() -> Date
    func sleep(_ seconds: Double) async throws
    func random() -> Double
}

public struct SystemLiveClock: LiveClock {
    public init() {}
    public func now() -> Date { Date() }
    public func sleep(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
    public func random() -> Double { Double.random(in: 0..<1) }
}

/// One open socket: its text frames, closed by either side.
public protocol LiveSocket: Sendable {
    /// The next text frame; throws `LiveClosed` when the socket closed.
    func receive() async throws -> String
    func close()
}

public struct LiveClosed: Error, Sendable, Equatable {
    public var code: Int
    public init(code: Int) { self.code = code }
}

/// What the connection needs of the app: open a socket, catch up, long-poll, take a page in.
public protocol LiveDriver: Sendable {
    /// `wss://chat.<bd>/api/live?since=<cursor>` with the bearer token and `X-Hearth-Device`.
    func openSocket() async throws -> any LiveSocket
    /// `chat-changes` until no more (the catch-up after a wake).
    func catchUp() async throws
    /// One `chat-wait` (up to 25 s), its page taken in.
    func longPoll() async throws
    /// A socket's `items` frame (its JSON text) taken in.
    func ingestFrame(_ text: String) async throws
    /// The connection's state changed (for the indicator).
    func stateChanged(_ state: LivePolicy.State) async
    /// The relay refused this device (403/4403) or the account (401): the connection has stopped.
    func refused(_ status: Int) async
}

/// The live connection: the WebSocket, else the long poll, by `LivePolicy`'s rule. Start it while chat is unlocked
/// on screen; stop it when the store locks. Nothing here logs and no frame leaves it but to the driver.
public actor LiveConnection {
    let driver: any LiveDriver
    let clock: any LiveClock
    /// `-HearthDemoChat` and tests: never a socket, only the long poll.
    let pollOnly: Bool
    public private(set) var policy = LivePolicy()
    public private(set) var state: LivePolicy.State = .offline
    private var runner: Task<Void, Never>?
    private var socket: (any LiveSocket)?
    private var current: Task<Void, Error>?
    private var woken = false
    /// How many sockets were opened (the tests count them).
    public private(set) var opens = 0

    public init(driver: any LiveDriver, clock: any LiveClock = SystemLiveClock(), pollOnly: Bool = false) {
        self.driver = driver; self.clock = clock; self.pollOnly = pollOnly
    }

    public var running: Bool { runner != nil }

    public func start() {
        guard runner == nil else { return }
        policy = LivePolicy()
        if pollOnly { policy.pollAlways() }
        runner = Task { [weak self] in await self?.loop() }
    }

    public func stop() async {
        runner?.cancel(); runner = nil
        current?.cancel(); current = nil
        socket?.close(); socket = nil
        await set(.offline)
    }

    /// The network or the foreground came back (`LivePolicy.wake`).
    public func wake() {
        guard runner != nil else { return }
        let now = clock.now()
        let what = pollOnly ? .repoll : policy.wake(at: now)
        Task { [driver] in try? await driver.catchUp() }
        switch what {
        case .keepSocket: return
        case .reconnectNow, .repoll:
            woken = true
            socket?.close(); socket = nil
            current?.cancel()
        }
    }

    private func set(_ s: LivePolicy.State) async {
        guard s != state else { return }
        state = s
        await driver.stateChanged(s)
    }

    private func stopped() -> Bool { runner == nil || Task.isCancelled }

    private func pause(_ seconds: Double) async {
        if woken { woken = false; return }
        let t = Task { [clock] in try await clock.sleep(seconds) }
        current = t
        _ = try? await t.value
        current = nil
        woken = false
    }

    private func loop() async {
        try? await driver.catchUp()
        while !stopped() {
            if policy.polling(at: clock.now()) {
                await pollOnce()
                continue
            }
            await socketOnce()
        }
    }

    private func pollOnce() async {
        await set(.polling)
        let t = Task { [driver] in try await driver.longPoll() }
        current = t
        do {
            try await t.value
            current = nil
            policy.pollAnswered()
        } catch {
            current = nil
            if stopped() { return }
            if woken { woken = false; return }
            if let s = Self.refusal(error) { await driver.refused(s); runner = nil; await set(.offline); return }
            await set(.reconnecting)
            await pause(policy.nextDelay(random: clock.random()))
        }
    }

    private func socketOnce() async {
        await set(policy.opened ? .reconnecting : .connecting)
        let s: any LiveSocket
        do {
            s = try await driver.openSocket()
        } catch {
            if stopped() { return }
            if let st = Self.refusal(error) { await driver.refused(st); runner = nil; await set(.offline); return }
            await set(.reconnecting)
            switch policy.dropped(at: clock.now(), random: clock.random()) {
            case .poll: return
            case .retry(let d): await pause(d)
            }
            return
        }
        socket = s
        opens += 1
        policy.socketOpened(at: clock.now())
        await set(.live)
        var retryAfter: Double?
        var closeCode = 0
        while !stopped() {
            // the next frame, or the watchdog: whichever comes first
            let frame: String?
            do {
                frame = try await withThrowingTaskGroup(of: String?.self) { g in
                    g.addTask { try await s.receive() }
                    // a socket's receive does not end by cancellation: the watchdog closes it, which ends it
                    g.addTask { [clock] in try await clock.sleep(LivePolicy.watchdog); s.close(); return nil }
                    let first = try await g.next() ?? nil
                    g.cancelAll()
                    return first
                }
            } catch let c as LiveClosed {
                closeCode = c.code; break
            } catch {
                break
            }
            guard let text = frame else {
                // no frame for 60 s: dead; reopen at once
                s.close(); socket = nil
                policy.watchdogFired()
                await set(.reconnecting)
                return
            }
            policy.frame(at: clock.now())
            let o = RelayJSON.object(text)
            switch o["type"] as? String {
            case "items":
                do { try await driver.ingestFrame(text) } catch { if let st = Self.refusal(error) { await driver.refused(st); s.close(); socket = nil; runner = nil; await set(.offline); return } }
            case "error":
                if let r = o["retry_after"] as? Double { retryAfter = r } else if let r = o["retry_after"] as? Int { retryAfter = Double(r) }
            default: break
            }
        }
        s.close()
        socket = nil
        if stopped() { return }
        if closeCode == 4403 { await driver.refused(403); runner = nil; await set(.offline); return }
        if woken { woken = false; await set(.reconnecting); return }
        await set(.reconnecting)
        switch policy.dropped(at: clock.now(), random: clock.random(), retryAfter: retryAfter) {
        case .poll: return
        case .retry(let d): await pause(d)
        }
    }

    /// 401 (signed out) or 403 (this device removed, the account may not chat): stop, do not retry.
    static func refusal(_ error: Error) -> Int? {
        if let c = error as? LiveClosed, c.code == 4403 { return 403 }
        if let e = error as? APIError, e.status == 401 || e.status == 403 { return e.status }
        return nil
    }
}
