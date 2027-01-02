import Foundation

/// The clocks the wait and the timeout read; the app's is the phone's, the tests' is a value they move.
public protocol EntryClock: Sendable {
    /// Wall clock, milliseconds since 1970 (the person can set it back).
    func wall() -> Int64
    /// A clock that keeps counting while the phone sleeps and cannot be set (monotonic), milliseconds.
    func mono() -> Int64
    /// Changes at every restart of the phone (the monotonic clock starts over with it).
    func boot() -> String
}

/// Where the one record lives (the Keychain in the app, a variable in the tests).
public protocol EntryStorage: AnyObject {
    func load() -> Data?
    func save(_ data: Data)
    func remove()
}

/// The answer to a try at the code.
public enum EntryResult: Equatable, Sendable {
    case opened
    /// Wrong; `triesLeft` free tries remain before the next wait (0: the wait has begun, `waitMs`).
    case wrong(triesLeft: Int, waitMs: Int64)
    case waiting(remainingMs: Int64)
    case noCode
}

/// What is kept: the kind, a salted hash (never the code), the count of wrong tries, when the wait began (wall clock AND
/// monotonic clock AND which boot), the person's own timeout, and whether the person was asked to set one.
struct EntryRecord: Codable, Equatable {
    var kind: String?
    var hash: EntryHash?
    var fails = 0
    var waitMs: Int64 = 0
    var waitWall: Int64 = 0
    var waitMono: Int64 = 0
    var waitBoot: String = ""
    var timeoutMinutes: Int?
    var offerAnswered = false
}

/// The Entry Code and what goes with it. Nothing here is the chat store's business: the code is a gate, not a key.
public final class EntryVault {
    private let storage: EntryStorage
    private let clock: EntryClock
    private var record: EntryRecord

    public init(storage: EntryStorage, clock: EntryClock) {
        self.storage = storage
        self.clock = clock
        if let d = storage.load(), let r = try? JSONDecoder().decode(EntryRecord.self, from: d) { record = r } else { record = EntryRecord() }
    }

    private func save() { if let d = try? JSONEncoder().encode(record) { storage.save(d) } }

    public var hasCode: Bool { record.hash != nil }
    public var kind: EntryKind? { record.kind.flatMap(EntryKind.init(rawValue:)) }
    public var failures: Int { record.fails }

    /// The person's own timeout, minutes (nil: the realm's default applies).
    public var timeoutMinutes: Int? {
        get { (record.timeoutMinutes ?? 0) >= 1 ? record.timeoutMinutes : nil }
        set { record.timeoutMinutes = newValue; save() }
    }

    /// Whether the person has answered the first offer (set one or "Not now").
    public var offerAnswered: Bool { record.offerAnswered }
    public func answerOffer() { record.offerAnswered = true; save() }

    /// Sets (or changes) the code. The caller has checked the rules and the confirmation. Clears the wrong-try count.
    @discardableResult
    public func set(kind: EntryKind, text: String, picks: [String]) -> Bool {
        guard let h = EntryHashing.create(EntryRules.secret(kind: kind, text: text, picks: picks)) else { return false }
        record.kind = kind.rawValue
        record.hash = h
        record.offerAnswered = true
        clearFailures()
        save()
        return true
    }

    /// Removes the code (after a right code was typed).
    public func clear() {
        record.kind = nil; record.hash = nil
        clearFailures()
        save()
    }

    /// Everything gone: the code, the wait, the timeout and the answer to the offer (the last account signed out).
    public func reset() {
        record = EntryRecord()
        storage.remove()
    }

    private func clearFailures() { record.fails = 0; record.waitMs = 0; record.waitWall = 0; record.waitMono = 0; record.waitBoot = "" }

    /// How long the current wait still has to run (0: a try is allowed now).
    public func remainingMs() -> Int64 {
        WrongCodeWait.remaining(waitMs: record.waitMs, startWall: record.waitWall, startMono: record.waitMono,
                                sameBoot: record.waitBoot == clock.boot(), nowWall: clock.wall(), nowMono: clock.mono())
    }

    /// A try at the code. The wait is checked first, and a try while waiting does not count again.
    public func check(kind: EntryKind, text: String, picks: [String]) -> EntryResult {
        guard let h = record.hash else { return .noCode }
        let left = remainingMs()
        if left > 0 { return .waiting(remainingMs: left) }
        // a try of another kind than the stored one is simply wrong
        if kind == self.kind && h.matches(EntryRules.secret(kind: kind, text: text, picks: picks)) {
            clearFailures(); save()
            return .opened
        }
        record.fails += 1
        let wait = WrongCodeWait.after(record.fails)
        if wait > 0 {
            record.waitMs = wait; record.waitWall = clock.wall(); record.waitMono = clock.mono(); record.waitBoot = clock.boot()
        } else {
            record.waitMs = 0
        }
        save()
        return .wrong(triesLeft: Swift.max(WrongCodeWait.freeTries - record.fails, 0), waitMs: wait)
    }
}
