import Foundation
import HearthAPI

/// One change to the address book made on the device and not yet taken by the suite: a new card, the changed fields
/// of a card, a card to the trash or back, a star. Kept in the account's copy (JSON under `ContactsQueue.key`, like
/// every list) and sent oldest first; a new card's uid is the device's own (`local-...`) until the suite names it.
public struct ContactOp: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case create, update, delete, restore, star, unstar }
    public var id: UUID
    public var created: Date
    public var kind: Kind
    public var uid: String
    public var input: ContactInput?
    public var tries: Int
    public var lastError: String?
    /// The suite refused it for good (a 4xx, a change over a phone's): it stays for the person to retry or discard.
    public var refused: Bool

    public init(kind: Kind, uid: String, input: ContactInput? = nil, created: Date = Date()) {
        self.id = UUID(); self.created = created; self.kind = kind; self.uid = uid; self.input = input
        self.tries = 0; self.refused = false
    }

    public static func newLocalUid() -> String { "local-\(UUID().uuidString.lowercased())" }
    public var isLocalCard: Bool { uid.hasPrefix("local-") }
}

/// The queue of address-book changes and what the screens show while it waits.
@MainActor
public struct ContactsQueue {
    public static let key = "outbox:contacts"
    public static let listKey = "contacts:all"
    public static let labelsKey = "contacts:labels"
    public static func cardKey(_ uid: String) -> String { "contact:\(uid)" }

    let cache: Cache
    public init(cache: Cache) { self.cache = cache }

    public var ops: [ContactOp] { cache.get(Self.key, as: [ContactOp].self)?.value ?? [] }
    public var pending: [ContactOp] { ops.filter { !$0.refused } }
    public func save(_ ops: [ContactOp]) { if ops.isEmpty { cache.remove(Self.key) } else { cache.put(Self.key, ops) } }

    /// Queues a change; a change to a card that waits to be made (or an edit after an edit) is folded into the one
    /// already waiting, so the suite sees one write.
    @discardableResult
    public func enqueue(_ op: ContactOp) -> ContactOp {
        var all = ops
        if let i = all.lastIndex(where: { $0.uid == op.uid && !$0.refused }) {
            let prev = all[i]
            switch (prev.kind, op.kind) {
            case (.create, .update), (.update, .update):
                all[i].input = Self.merge(prev.input, op.input)
                save(all); return all[i]
            case (.create, .delete):
                // never made on the suite: nothing to send
                all.remove(at: i); save(all); return op
            case (.create, .star), (.create, .unstar):
                var input = prev.input ?? ContactInput()
                input.starred = op.kind == .star
                all[i].input = input
                save(all); return all[i]
            case (.star, .unstar), (.unstar, .star):
                all.remove(at: i); save(all); return op
            default: break
            }
        }
        all.append(op)
        save(all)
        return op
    }

    /// `b`'s fields over `a`'s (a later edit wins field by field; the first etag read stays).
    static func merge(_ a: ContactInput?, _ b: ContactInput?) -> ContactInput {
        guard var out = a else { return b ?? ContactInput() }
        guard let b else { return out }
        if b.given != nil { out.given = b.given }
        if b.family != nil { out.family = b.family }
        if b.prefix != nil { out.prefix = b.prefix }
        if b.additional != nil { out.additional = b.additional }
        if b.suffix != nil { out.suffix = b.suffix }
        if b.name != nil { out.name = b.name }
        if b.nickname != nil { out.nickname = b.nickname }
        if b.org != nil { out.org = b.org }
        if b.title != nil { out.title = b.title }
        if b.birthday != nil { out.birthday = b.birthday }
        if b.note != nil { out.note = b.note }
        if b.emails != nil { out.emails = b.emails }
        if b.tels != nil { out.tels = b.tels }
        if b.urls != nil { out.urls = b.urls }
        if b.addresses != nil { out.addresses = b.addresses }
        if b.labels != nil { out.labels = b.labels }
        if b.starred != nil { out.starred = b.starred }
        if out.etag == nil { out.etag = b.etag }
        return out
    }

    public func discard(_ id: UUID) { save(ops.filter { $0.id != id }) }

    public func retry(_ id: UUID) {
        var all = ops
        if let i = all.firstIndex(where: { $0.id == id }) { all[i].refused = false; all[i].lastError = nil; all[i].input?.etag = nil }
        save(all)
    }

    /// The list as it will be once the queue is through: a new card shown, an edit laid over its card, a deleted card
    /// gone, a restored one back, a star moved.
    public static func overlay(_ ops: [ContactOp], on list: [Contact], trash: [Contact] = []) -> [Contact] {
        var out = list
        for op in ops where !op.refused {
            switch op.kind {
            case .create:
                if !out.contains(where: { $0.uid == op.uid }) { out.append(apply(op.input, to: Contact(uid: op.uid))) }
            case .update:
                if let i = out.firstIndex(where: { $0.uid == op.uid }) { out[i] = apply(op.input, to: out[i]) }
            case .delete:
                out.removeAll { $0.uid == op.uid }
            case .restore:
                if !out.contains(where: { $0.uid == op.uid }), var c = trash.first(where: { $0.uid == op.uid }) { c.trashed = nil; out.append(c) }
            case .star, .unstar:
                if let i = out.firstIndex(where: { $0.uid == op.uid }) { out[i].starred = op.kind == .star }
            }
        }
        return out
    }

    /// A card with the input's fields laid over it (what the screens show before the suite answers).
    public static func apply(_ input: ContactInput?, to card: Contact) -> Contact {
        guard let i = input else { return card }
        var c = card
        var n = c.n ?? ContactName()
        if let v = i.given { n.given = v }
        if let v = i.family { n.family = v }
        c.n = n
        if i.given != nil || i.family != nil {
            let name = [n.given, n.family].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            c.name = name.isEmpty ? nil : name
        }
        if let v = i.name { c.name = v }
        if let v = i.nickname { c.nickname = v }
        if let v = i.org { c.org = v }
        if let v = i.title { c.title = v }
        if let v = i.birthday { c.birthday = v }
        if let v = i.note { c.note = v }
        if let v = i.emails { c.emails = v; c.email = v.first?.value }
        if let v = i.tels { c.tels = v; c.tel = v.first?.value }
        if let v = i.urls { c.urls = v }
        if let v = i.addresses { c.addresses = v }
        if let v = i.labels { c.labels = v }
        if let v = i.starred { c.starred = v }
        return c
    }
}

/// Sends the queue, oldest first, through the calls given. A dropped connection stops the round (the next round, on
/// the network's return or the next foreground, goes on); a refusal (a 4xx: a change over a phone's is a 409) marks
/// that change refused with the suite's sentence and the round goes on. A new card's local uid is replaced in the
/// changes behind it by the uid the suite gave.
@MainActor
public struct ContactsSender {
    public struct Calls {
        public var create: @MainActor (ContactInput) async throws -> Contact
        public var update: @MainActor (String, ContactInput) async throws -> Contact
        public var delete: @MainActor (String) async throws -> Void
        public var restore: @MainActor (String) async throws -> Contact
        public var star: @MainActor (String, Bool) async throws -> Void
        public init(create: @escaping @MainActor (ContactInput) async throws -> Contact,
                    update: @escaping @MainActor (String, ContactInput) async throws -> Contact,
                    delete: @escaping @MainActor (String) async throws -> Void,
                    restore: @escaping @MainActor (String) async throws -> Contact,
                    star: @escaping @MainActor (String, Bool) async throws -> Void) {
            self.create = create; self.update = update; self.delete = delete; self.restore = restore; self.star = star
        }
    }

    let queue: ContactsQueue
    let calls: Calls
    public init(queue: ContactsQueue, calls: Calls) { self.queue = queue; self.calls = calls }

    public struct Round: Sendable, Equatable {
        public var sent = 0
        public var refused = 0
        public var offline = false
        /// Local uid -> the suite's.
        public var renamed: [String: String] = [:]
        public init() {}
    }

    @discardableResult
    public func flush() async -> Round {
        var round = Round()
        while let op = queue.ops.first(where: { !$0.refused }) {
            do {
                switch op.kind {
                case .create:
                    let made = try await calls.create(op.input ?? ContactInput())
                    round.renamed[op.uid] = made.uid
                    rename(op.uid, to: made.uid)
                    queue.cache.put(ContactsQueue.cardKey(made.uid), made)
                case .update:
                    let card = try await calls.update(op.uid, op.input ?? ContactInput())
                    queue.cache.put(ContactsQueue.cardKey(card.uid), card)
                case .delete:
                    do { try await calls.delete(op.uid) } catch let e as APIError where e.isNotFound { /* gone already */ }
                    queue.cache.remove(ContactsQueue.cardKey(op.uid))
                case .restore:
                    _ = try await calls.restore(op.uid)
                case .star, .unstar:
                    try await calls.star(op.uid, op.kind == .star)
                }
                queue.save(queue.ops.filter { $0.id != op.id })
                round.sent += 1
            } catch let e as APIError where e.isOffline {
                mark(op.id, error: e.message, refused: false)
                round.offline = true
                break
            } catch {
                let e = error as? APIError
                let refuse = e.map { (400..<500).contains($0.status) && $0.status != 401 && $0.status != 429 } ?? false
                mark(op.id, error: userMessage(error), refused: refuse)
                if !refuse { round.offline = true; break }   // a 5xx: try the round again later
                round.refused += 1
            }
        }
        return round
    }

    private func mark(_ id: UUID, error: String, refused: Bool) {
        var all = queue.ops
        if let i = all.firstIndex(where: { $0.id == id }) { all[i].tries += 1; all[i].lastError = error; all[i].refused = refused }
        queue.save(all)
    }

    private func rename(_ local: String, to uid: String) {
        var all = queue.ops
        for i in all.indices where all[i].uid == local { all[i].uid = uid }
        queue.save(all)
    }
}
