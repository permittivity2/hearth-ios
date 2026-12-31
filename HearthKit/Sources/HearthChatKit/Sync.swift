import Foundation
import HearthAPI

/// What a page did once the core took it in.
public struct IngestOutcome: Sendable, Equatable {
    /// The accounts whose signed device lists the core needs before it can check the members.
    public var listsNeeded: [String]
    public init(listsNeeded: [String] = []) { self.listsNeeded = listsNeeded }
}

/// The device's side of the sync, around hearth-chat-core (the app's engine): take a page in, take an identity in,
/// write the device's state into the encrypted store. Calls that need the store unlocked throw when it is locked.
public protocol ChatSyncCore: Sendable {
    /// The cursor this device processed last ("" before the first page).
    func cursor() async -> String
    /// A `chat-changes` / `chat-wait` page (only its new items, as `{"items":[...]}`) through the core; the events applied
    /// to the device's records.
    func ingest(_ pageJSON: String) async throws -> IngestOutcome
    /// A `chat-identity` answer for `address` (a 404 answer: nil).
    func trust(_ address: String, answer: String?) async throws
    /// The cursor kept and the store written: before the ack, always (the relay deletes what every device acked).
    func commit(cursor: String) async throws
    /// Work the events left (a member's leave to commit), after the ack.
    func afterAck() async throws
}

/// The sync loop: `chat-changes` pages from the device's cursor until `more` is false (50 at most a round), each page
/// taken in, the store written, then acked (`chat-ack`). A page whose items this device has seen already (a socket
/// frame and a poll racing) is not taken in twice. The order is the contract the tests check: ingest, the lists the
/// core asked for, commit (the store on disk), ack.
public struct ChatSync: Sendable {
    public let relay: any ChatTransport
    public let device: String
    public let core: any ChatSyncCore
    public static let pageSize = 200

    public init(relay: any ChatTransport, device: String, core: any ChatSyncCore) {
        self.relay = relay; self.device = device; self.core = core
    }

    /// Everything after the cursor. Answers how many new items were taken in.
    @discardableResult
    public func run() async throws -> Int {
        var total = 0
        for _ in 0..<50 {
            let since = await core.cursor()
            let page = try await relay.call("GET", "/changes", query: [URLQueryItem(name: "since", value: since), URLQueryItem(name: "limit", value: String(Self.pageSize))], device: device)
            let (n, more) = try await take(page)
            total += n
            if !more { break }
        }
        return total
    }

    /// One long poll (`chat-wait`, up to 25 s), taken in.
    @discardableResult
    public func waitOnce(timeout: Int = 25) async throws -> Int {
        let since = await core.cursor()
        let page = try await relay.call("GET", "/wait", query: [URLQueryItem(name: "since", value: since), URLQueryItem(name: "timeout", value: String(timeout))], body: nil, device: device, timeout: TimeInterval(timeout + 35))
        let (n, more) = try await take(page)
        if more { return n + (try await run()) }
        return n
    }

    /// A page (from `chat-changes`, `chat-wait` or a socket's `items` frame): (new items taken in, more to fetch).
    @discardableResult
    public func take(_ pageJSON: String) async throws -> (Int, Bool) {
        let o = RelayJSON.object(pageJSON)
        let have = RelayJSON.seq(await core.cursor())
        let items = (o["items"] as? [[String: Any]]) ?? []
        let fresh = items.filter { it in
            guard let h = have, let s = RelayJSON.seq(it["seq"] as? String) else { return true }
            return s > h
        }
        let more = o["more"] as? Bool ?? false
        let pageCursor = o["cursor"] as? String
        if fresh.isEmpty {
            // nothing new: the cursor may still move on (never backwards); nothing to ack
            if let c = pageCursor, let n = RelayJSON.seq(c), n > (have ?? -1) { try await core.commit(cursor: c) }
            return (0, more)
        }
        let out = try await core.ingest(RelayJSON.string(["items": fresh]))
        for a in out.listsNeeded {
            let answer: String?
            do {
                answer = try await relay.call("GET", "/identity/" + RelayJSON.pathComponent(a), device: device)
            } catch let e as APIError where e.status == 404 {
                answer = nil
            }
            try await core.trust(a, answer: answer)
        }
        let cursor = pageCursor ?? (fresh.last?["seq"] as? String) ?? ""
        try await core.commit(cursor: cursor)
        _ = try await relay.call("POST", "/ack", body: RelayJSON.string(["cursor": cursor]), device: device)
        try await core.afterAck()
        return (fresh.count, more)
    }
}

/// The background check while the store is locked (Gardner's rule: never decrypt while locked): how many items wait
/// for this device after the last cursor it processed, WITHOUT an ack and without moving the cursor, so the next
/// unlocked sync takes them in as usual. At most one content-free notification per batch: `notifiedSeq` is the
/// newest item a notification was raised for.
public struct LockedCheck: Sendable {
    public struct Hint: Codable, Sendable, Equatable {
        public var device: String
        public var cursor: String
        public var notifiedSeq: Int64
        public init(device: String, cursor: String, notifiedSeq: Int64 = 0) { self.device = device; self.cursor = cursor; self.notifiedSeq = notifiedSeq }
    }
    public struct Result: Sendable, Equatable {
        public var waiting: Int
        public var notify: Bool
        public var hint: Hint
    }

    public let relay: any ChatTransport
    public init(relay: any ChatTransport) { self.relay = relay }

    public func run(_ hint: Hint) async throws -> Result {
        let page = try await relay.call("GET", "/changes", query: [URLQueryItem(name: "since", value: hint.cursor), URLQueryItem(name: "limit", value: "50")], device: hint.device)
        let o = RelayJSON.object(page)
        let items = (o["items"] as? [[String: Any]]) ?? []
        let have = RelayJSON.seq(hint.cursor) ?? 0
        let seqs = items.compactMap { RelayJSON.seq($0["seq"] as? String) }.filter { $0 > have }
        let newest = seqs.max() ?? 0
        var h = hint
        let notify = newest > hint.notifiedSeq && !seqs.isEmpty
        if notify { h.notifiedSeq = newest }
        return Result(waiting: seqs.count, notify: notify, hint: h)
    }
}
