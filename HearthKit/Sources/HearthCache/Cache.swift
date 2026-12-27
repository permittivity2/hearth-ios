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
    /// Saved draft to delete once this went out.
    public var draftUid: Int64?
    /// File names under `Outbox/<id>/`.
    public var attachments: [String]
    public var tries: Int
    public var lastError: String?
    /// The suite refused it for good (a 4xx): it stays for the person to fix or discard.
    public var refused: Bool

    public init(to: [String], cc: [String], bcc: [String], subject: String, text: String, inReplyTo: String?, draftUid: Int64?, attachments: [String]) {
        self.id = UUID(); self.created = Date()
        self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.text = text
        self.inReplyTo = inReplyTo; self.draftUid = draftUid; self.attachments = attachments
        self.tries = 0; self.refused = false
    }

    public var request: SendMailRequest { SendMailRequest(to: to, cc: cc, bcc: bcc, subject: subject, text: text, inReplyTo: inReplyTo) }
}

/// The on-device copy (SwiftData). Lists are stored as the API's JSON under a key; the UI shows them at once and
/// says how old they are, then asks the suite.
@MainActor
public final class Cache {
    public let container: ModelContainer
    public var context: ModelContext { container.mainContext }

    public static let schema = Schema([CachedList.self, OutboxMessage.self])

    public init(inMemory: Bool = false) throws {
        let config = ModelConfiguration(schema: Self.schema, isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: Self.schema, configurations: [config])
    }

    public func put<T: Encodable>(_ key: String, _ value: T, at date: Date = Date()) {
        guard let data = try? JSONCoding.encoder.encode(value) else { return }
        let k = key
        if let existing = try? context.fetch(FetchDescriptor<CachedList>(predicate: #Predicate { $0.key == k })).first {
            existing.json = data
            existing.updated = date
        } else {
            context.insert(CachedList(key: key, json: data, updated: date))
        }
        try? context.save()
    }

    public func get<T: Decodable>(_ key: String, as: T.Type = T.self) -> (value: T, updated: Date)? {
        let k = key
        guard let row = try? context.fetch(FetchDescriptor<CachedList>(predicate: #Predicate { $0.key == k })).first,
              let v = try? JSONCoding.decoder.decode(T.self, from: row.json) else { return nil }
        return (v, row.updated)
    }

    public func remove(_ key: String) {
        let k = key
        try? context.delete(model: CachedList.self, where: #Predicate { $0.key == k })
        try? context.save()
    }

    /// Everything but the outbox (Settings, "Clear the copy on this device").
    public func clearLists() {
        try? context.delete(model: CachedList.self)
        try? context.save()
    }

    /// Everything (sign out).
    public func clearAll() {
        try? context.delete(model: CachedList.self)
        try? context.delete(model: OutboxMessage.self)
        try? context.save()
        try? FileManager.default.removeItem(at: Self.outboxFolder)
    }

    public var listCount: Int { (try? context.fetchCount(FetchDescriptor<CachedList>())) ?? 0 }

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

    // MARK: outbox
    public static var outboxFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Outbox", isDirectory: true)
    }

    public func outbox() -> [OutboxMessage] {
        (try? context.fetch(FetchDescriptor<OutboxMessage>(sortBy: [SortDescriptor(\.created)]))) ?? []
    }

    /// Queues a message; files are copied in so the picker's copies may go.
    @discardableResult
    public func enqueue(_ request: SendMailRequest, draftUid: Int64? = nil, files: [URL] = []) throws -> OutboxMessage {
        let m = OutboxMessage(to: request.to, cc: request.cc, bcc: request.bcc, subject: request.subject, text: request.text,
                              inReplyTo: request.inReplyTo, draftUid: draftUid, attachments: [])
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
