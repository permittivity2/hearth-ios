import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

@MainActor
@Suite(.serialized) struct CacheTests {
    @Test func keepsTheLastAnswer() throws {
        let cache = try Cache(inMemory: true)
        let page = MailPage(mailbox: "INBOX", items: [MailHeader(uid: 1, subject: "a")])
        cache.put(Cache.mailKey("INBOX"), page)
        cache.put(Cache.mailKey("INBOX"), MailPage(mailbox: "INBOX", items: [MailHeader(uid: 2, subject: "b")]))
        let got = cache.get(Cache.mailKey("INBOX"), as: MailPage.self)
        #expect(got?.value.items.map(\.uid) == [2])
        #expect(cache.listCount == 1)
        cache.clearLists()
        #expect(cache.get(Cache.mailKey("INBOX"), as: MailPage.self) == nil)
    }

    @Test func outboxSendsAndStopsWhenOffline() async throws {
        let cache = try Cache(inMemory: true)
        cache.clearAll()
        try cache.enqueue(SendMailRequest(to: ["a@x.org"], subject: "1", text: "t"))
        try cache.enqueue(SendMailRequest(to: ["a@x.org"], subject: "2", text: "t"))
        var online = false
        var sent: [String] = []
        let sender = OutboxSender(cache: cache) { req, _, _ in
            if !online { throw APIError(status: 0, message: "no connection") }
            sent.append(req.subject)
        }
        #expect(await sender.flush() == 0)
        #expect(cache.outbox().count == 2)
        #expect(cache.outbox().first?.lastError == "no connection")
        online = true
        #expect(await sender.flush() == 2)
        #expect(sent == ["1", "2"])
        #expect(cache.outbox().isEmpty)
    }

    @Test func outboxKeepsARefusal() async throws {
        let cache = try Cache(inMemory: true)
        cache.clearAll()
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("att.txt")
        try Data("x".utf8).write(to: f)
        let m = try cache.enqueue(SendMailRequest(to: ["nobody"], subject: "s", text: "t"), files: [f])
        #expect(FileManager.default.fileExists(atPath: cache.attachmentURLs(of: m)[0].path))
        let sender = OutboxSender(cache: cache) { _, _, _ in throw APIError(status: 400, message: "'nobody' is not an address") }
        #expect(await sender.flush() == 0)
        #expect(cache.outbox().first?.refused == true)
        #expect(cache.outbox().first?.lastError == "'nobody' is not an address")
        // refused messages are not retried
        #expect(await sender.flush() == 0)
        #expect(cache.outbox().first?.tries == 1)
    }

    @Test func pollReportsOnlyNewUnseen() {
        let changes = MailChanges(cursor: "c2", mailboxes: [
            MailboxChanges(name: "INBOX", changed: [MailChange(uid: 5, seen: false, from: "a", subject: "new"), MailChange(uid: 6, seen: true, from: "b", subject: "read")]),
            MailboxChanges(name: "Junk", changed: [MailChange(uid: 1, seen: false, from: "s", subject: "spam")]),
        ])
        #expect(MailPoll.newMessages(changes, hadCursor: false).isEmpty)
        #expect(MailPoll.newMessages(changes, hadCursor: true).map(\.uid) == [5])
    }
}

extension MailboxChanges {
    init(name: String, changed: [MailChange]) {
        self = try! JSONCoding.decoder.decode(MailboxChanges.self, from: Data("{\"name\":\"\(name)\"}".utf8))
        self.changed = changed
    }
}
