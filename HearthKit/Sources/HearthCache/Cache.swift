import Foundation
import SwiftData
import HearthAPI

/// One list's last answer, as the API gave it: the headers of a folder, the notes, a drive folder, a note's body.
@Model
public final class CachedList {
    @Attribute(.unique) public var key: String
    public var json: Data
    public var updated: Date
    public init(key: String, json: Data, updated: Date) { self.key = key; self.json = json; self.updated = updated }
}

/// A message written on the device, waiting to go out (`mail-send`); attachments are copies in the outbox folder.
@Model
public final class OutboxMessage {
    @Attribute(.unique) public var id: UUID
    public var created: Date
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var text: String
    public var inReplyTo: String?
    /// The address it goes out from (the compose's From row; nil: the account's own).
    public var from: String? = nil
    /// The person chose the From (sent as `from_chosen`; nil: the app only defaulted it, or 0.6.0 wrote it).
    public var fromChosen: Bool? = nil
    /// Saved draft to delete once this went out.
    public var draftUid: Int64?
    /// File names under `Outbox/<id>/`.
    public var attachments: [String]
    public var tries: Int
    public var lastError: String?
    /// The suite refused it for good (a 4xx): it stays for the person to fix or discard.
    public var refused: Bool
    /// The attached account it goes out from (nil: written by 0.2.0, before there were several; adopted by the first
    /// account at the migration).
    public var account: String? = nil

    public init(to: [String], cc: [String], bcc: [String], subject: String, text: String, inReplyTo: String?, draftUid: Int64?, attachments: [String]) {
        self.id = UUID(); self.created = Date()
        self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.text = text
        self.inReplyTo = inReplyTo; self.draftUid = draftUid; self.attachments = attachments
        self.tries = 0; self.refused = false
    }

    /// Sent as plain addresses, whatever an older version queued (`Name <address>` as one entry, a name cut at its
    /// comma): read again with `AddressList`.
    public var request: SendMailRequest {
        let fix = { (l: [String]) in l.isEmpty ? l : AddressList.normalize(l).addresses }
        return SendMailRequest(to: fix(to), cc: fix(cc), bcc: fix(bcc), subject: subject, text: text, from: from, inReplyTo: inReplyTo,
                        fromChosen: from == nil ? nil : (fromChosen ?? false))
    }
}

/// The on-device copy (SwiftData). Lists are stored as the API's JSON under a key; the UI shows them at once and
/// says how old they are, then asks the suite.
///
/// One store holds every attached account: a `Cache` made with an account (`scoped(_:)`) prefixes its keys with
/// `acct:<id>|` and sees only that account's lists and outbox; the unscoped one (`account` empty) sees everything
/// (the migration, the UI tests' fresh start).
@MainActor
public final class Cache {
    public let container: ModelContainer
    public var context: ModelContext { container.mainContext }
    /// The account this copy belongs to; empty: the whole store.
    public let account: String

    public static let schema = Schema([CachedList.self, OutboxMessage.self])

    public init(inMemory: Bool = false) throws {
        let config = ModelConfiguration(schema: Self.schema, isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: Self.schema, configurations: [config])
        account = ""
    }

    public init(container: ModelContainer, account: String) {
        self.container = container
        self.account = account
    }

    /// The same store, seen as one account's copy.
    public func scoped(_ account: String) -> Cache { Cache(container: container, account: account) }

    static func prefix(_ account: String) -> String { "acct:\(account)|" }
    private var prefix: String { account.isEmpty ? "" : Self.prefix(account) }
    func scopedKey(_ key: String) -> String { prefix + key }

    public func put<T: Encodable>(_ key: String, _ value: T, at date: Date = Date()) {
        guard let data = try? JSONCoding.encoder.encode(value) else { return }
        let k = scopedKey(key)
        if let existing = try? context.fetch(FetchDescriptor<CachedList>(predicate: #Predicate { $0.key == k })).first {
            existing.json = data
            existing.updated = date
        } else {
            context.insert(CachedList(key: k, json: data, updated: date))
        }
        try? context.save()
    }

    public func get<T: Decodable>(_ key: String, as: T.Type = T.self) -> (value: T, updated: Date)? {
        let k = scopedKey(key)
        guard let row = try? context.fetch(FetchDescriptor<CachedList>(predicate: #Predicate { $0.key == k })).first,
              let v = try? JSONCoding.decoder.decode(T.self, from: row.json) else { return nil }
        return (v, row.updated)
    }

    public func remove(_ key: String) {
        let k = scopedKey(key)
        try? context.delete(model: CachedList.self, where: #Predicate { $0.key == k })
        try? context.save()
    }

    /// Everything but the outbox (Settings, "Clear the copy on this device"): this account's lists.
    public func clearLists() {
        if account.isEmpty {
            try? context.delete(model: CachedList.self)
        } else {
            let p = prefix
            try? context.delete(model: CachedList.self, where: #Predicate { $0.key.starts(with: p) })
        }
        try? context.save()
    }

    /// Everything of this account: its lists, its outbox and the outbox's files (a detach); unscoped, the whole store.
    public func clearAll() {
        if account.isEmpty {
            try? context.delete(model: CachedList.self)
            try? context.delete(model: OutboxMessage.self)
            try? context.save()
            try? FileManager.default.removeItem(at: Self.outboxFolder)
            return
        }
        clearLists()
        for m in outbox() { removeFromOutbox(m) }
        try? context.save()
    }

    public var listCount: Int {
        if account.isEmpty { return (try? context.fetchCount(FetchDescriptor<CachedList>())) ?? 0 }
        let p = prefix
        return (try? context.fetchCount(FetchDescriptor<CachedList>(predicate: #Predicate { $0.key.starts(with: p) }))) ?? 0
    }

    /// 0.2.0's copy (keys without an account, an outbox without one) becomes `account`'s: the migration of a single
    /// signed-in install, so nothing is asked again and nothing waiting is lost. Run on the unscoped cache.
    public func adoptUnscoped(into account: String) {
        let marker = "acct:"
        let rows = (try? context.fetch(FetchDescriptor<CachedList>(predicate: #Predicate { !$0.key.starts(with: marker) }))) ?? []
        let target = Self.prefix(account)
        for row in rows {
            let newKey = target + row.key
            if let clash = try? context.fetch(FetchDescriptor<CachedList>(predicate: #Predicate { $0.key == newKey })).first {
                context.delete(clash)
            }
            row.key = newKey
        }
        let orphans = (try? context.fetch(FetchDescriptor<OutboxMessage>(predicate: #Predicate { $0.account == nil }))) ?? []
        for m in orphans { m.account = account }
        try? context.save()
    }

    // MARK: keys
    public static func mailKey(_ mailbox: String) -> String { "mail:\(mailbox)" }
    public static func messageKey(_ mailbox: String, _ uid: Int64) -> String { "msg:\(mailbox):\(uid)" }
    public static let mailboxesKey = "mailboxes"
    public static let notesKey = "notes"
    public static func noteKey(_ id: Int64) -> String { "note:\(id)" }
    public static func driveKey(_ id: Int64?) -> String { "drive:\(id.map(String.init) ?? "top")" }
    public static let cursorKey = "mail-changes-cursor"
    public static let indexKey = "index"
    public static let accountKey = "account"
    /// The invite box's last answer (`invites`).
    public static let invitesKey = "invites"
    public static let identitiesKey = "mail-identities"
    /// The INBOX unread count `mail-changes` last gave (an account not on screen keeps its count by it).
    public static let inboxUnreadKey = "inbox-unread"

    // MARK: outbox
    public static var outboxFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Outbox", isDirectory: true)
    }

    /// This account's messages waiting, oldest first (unscoped: every account's).
    public func outbox() -> [OutboxMessage] {
        if account.isEmpty {
            return (try? context.fetch(FetchDescriptor<OutboxMessage>(sortBy: [SortDescriptor(\.created)]))) ?? []
        }
        let a: String? = account
        return (try? context.fetch(FetchDescriptor<OutboxMessage>(predicate: #Predicate { $0.account == a }, sortBy: [SortDescriptor(\.created)]))) ?? []
    }

    /// Queues a message; files are copied in so the picker's copies may go.
    @discardableResult
    public func enqueue(_ request: SendMailRequest, draftUid: Int64? = nil, files: [URL] = []) throws -> OutboxMessage {
        let m = OutboxMessage(to: request.to, cc: request.cc, bcc: request.bcc, subject: request.subject, text: request.text,
                              inReplyTo: request.inReplyTo, draftUid: draftUid, attachments: [])
        m.account = account.isEmpty ? nil : account
        m.from = request.from
        m.fromChosen = request.fromChosen
        if !files.isEmpty {
            let dir = Self.outboxFolder.appendingPathComponent(m.id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var names: [String] = []
            for f in files {
                var name = f.lastPathComponent
                var n = 1
                while names.contains(name) { n += 1; name = "\(n)-\(f.lastPathComponent)" }
                try FileManager.default.copyItem(at: f, to: dir.appendingPathComponent(name))
                names.append(name)
            }
            m.attachments = names
        }
        context.insert(m)
        try context.save()
        return m
    }

    public func attachmentURLs(of m: OutboxMessage) -> [URL] {
        let dir = Self.outboxFolder.appendingPathComponent(m.id.uuidString, isDirectory: true)
        return m.attachments.map { dir.appendingPathComponent($0) }
    }

    public func removeFromOutbox(_ m: OutboxMessage) {
        try? FileManager.default.removeItem(at: Self.outboxFolder.appendingPathComponent(m.id.uuidString, isDirectory: true))
        context.delete(m)
        try? context.save()
    }

    public func save() { try? context.save() }

    /// After an update: the messages the suite refused because an entry was not an address (`'Name <a@b>' is not an
    /// address`) have their lists read again and wait to go once more. How many.
    @discardableResult
    public func repairRefusedAddresses() -> Int {
        var n = 0
        for m in outbox() where m.refused && (m.lastError ?? "").localizedCaseInsensitiveContains("not an address") {
            let lists = [m.to, m.cc, m.bcc].map { AddressList.normalize($0) }
            guard lists.allSatisfy({ $0.invalid.isEmpty }), !lists[0].addresses.isEmpty else { continue }
            m.to = lists[0].addresses; m.cc = lists[1].addresses; m.bcc = lists[2].addresses
            m.refused = false; m.lastError = nil; m.tries = 0
            n += 1
        }
        if n > 0 { save() }
        return n
    }
}

/// Sends what waits in the outbox, oldest first. A message the suite refuses (a 4xx) stays with the sentence and is
/// not retried; a dropped connection stops the round (the next round, on the network's return or the next foreground,
/// goes on).
@MainActor
public struct OutboxSender {
    public typealias Send = @MainActor (SendMailRequest, [URL], Int64?) async throws -> Void
    let cache: Cache
    let send: Send
    public init(cache: Cache, send: @escaping Send) { self.cache = cache; self.send = send }

    /// How many went out.
    @discardableResult
    public func flush() async -> Int {
        var sent = 0
        for m in cache.outbox() where !m.refused {
            do {
                m.tries += 1
                try await send(m.request, cache.attachmentURLs(of: m), m.draftUid)
                cache.removeFromOutbox(m)
                sent += 1
            } catch let e as APIError where e.isOffline {
                m.lastError = e.message
                cache.save()
                break
            } catch {
                m.lastError = userMessage(error)
                if let e = error as? APIError, (400..<500).contains(e.status), e.status != 401, e.status != 429 { m.refused = true }
                cache.save()
            }
        }
        return sent
    }
}

/// What a `mail-changes` answer means for the notification: the new unseen messages of the inbox, and the cursor
/// to keep. The first answer (no cursor kept) reports nothing.
public enum MailPoll {
    public static func newMessages(_ changes: MailChanges, hadCursor: Bool, mailbox: String = "INBOX") -> [MailChange] {
        guard hadCursor else { return [] }
        return changes.mailboxes.filter { $0.name == mailbox }.flatMap { $0.changed ?? [] }.filter { !$0.isSeen && !$0.isGone }
    }
}
