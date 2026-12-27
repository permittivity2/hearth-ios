import Testing
import Foundation
@testable import HearthAPI
@testable import HearthAuth
@testable import HearthCache

private let meta = OAuthMetadata(issuer: "i", authorizationEndpoint: "https://login.example.net/a", tokenEndpoint: "https://login.example.net/t")
private func session(_ bd: String, _ email: String?, token: String = "A") -> StoredSession {
    StoredSession(baseDomain: bd, email: email, clientId: "app_\(bd)", oauth: meta,
                  tokens: TokenSet(accessToken: token, refreshToken: "R", expiresAt: 2_000_000_000, scope: nil))
}

@Suite struct AccountStoreTests {
    @Test func accountsKeepTheirOwnSessions() throws {
        let store = SessionStore(store: MemoryStore())
        try store.upsert(AccountRecord(id: "a", baseDomain: "example.net", email: "ann@example.net"))
        try store.upsert(AccountRecord(id: "b", baseDomain: "example.org", email: "bob@example.org"))
        try store.save(session("example.net", "ann@example.net", token: "TA"), for: "a")
        try store.save(session("example.org", "bob@example.org", token: "TB"), for: "b")
        #expect(store.accounts().map(\.id) == ["a", "b"])
        #expect(store.session("a")?.tokens.accessToken == "TA")
        #expect(store.session("b")?.tokens.accessToken == "TB")
        // upsert replaces by id, keeps the order
        try store.upsert(AccountRecord(id: "a", baseDomain: "example.net", email: "ann2@example.net"))
        #expect(store.accounts().map(\.email) == ["ann2@example.net", "bob@example.org"])
    }

    @Test func detachRemovesOnlyThatAccount() throws {
        let memory = MemoryStore()
        let store = SessionStore(store: memory)
        for (id, bd) in [("a", "example.net"), ("b", "example.net"), ("c", "example.org")] {
            try store.upsert(AccountRecord(id: id, baseDomain: bd, email: "\(id)@\(bd)"))
            try store.save(session(bd, "\(id)@\(bd)"), for: id)
        }
        store.saveClientId("app_net", for: "example.net", redirect: "x:/r")
        store.saveClientId("app_org", for: "example.org", redirect: "x:/r")
        store.removeAccount("a", redirect: "x:/r")
        #expect(store.accounts().map(\.id) == ["b", "c"])
        #expect(store.session("a") == nil)
        #expect(store.session("b") != nil)
        // another account of example.net is left: its registration stays
        #expect(store.clientId(for: "example.net", redirect: "x:/r") == "app_net")
        store.removeAccount("c", redirect: "x:/r")
        #expect(store.clientId(for: "example.org", redirect: "x:/r") == nil)
        #expect(!memory.keys.contains("session:c"))
        store.removeAllAccounts()
        #expect(store.accounts().isEmpty)
        #expect(memory.keys.allSatisfy { $0.hasPrefix("client:") })
    }

    @Test func sameAccountIsTheSameSuiteAndAddress() {
        let r = AccountRecord(id: "a", baseDomain: "example.net", email: "Ann@example.net")
        #expect(r.isSame(baseDomain: "example.net", email: "ann@example.net"))
        #expect(!r.isSame(baseDomain: "example.org", email: "ann@example.net"))
        #expect(!r.isSame(baseDomain: "example.net", email: nil))
    }
}

@Suite struct MigrationTests {
    @Test func aSingleSessionBecomesTheFirstAccount() throws {
        let memory = MemoryStore()
        // 0.2.0 kept one item `session`
        try memory.write("session", try JSONEncoder().encode(session("example.net", "ann@example.net", token: "OLD")))
        let store = SessionStore(store: memory)
        let id = store.migrateLegacySession(newId: { "m1" })
        #expect(id == "m1")
        #expect(store.accounts() == [AccountRecord(id: "m1", baseDomain: "example.net", email: "ann@example.net")])
        // the same tokens: no new sign-in
        #expect(store.session("m1")?.tokens.accessToken == "OLD")
        #expect(memory.read("session") == nil)
        // a second start finds nothing to move
        #expect(store.migrateLegacySession(newId: { "m2" }) == nil)
        #expect(store.accounts().count == 1)
    }

    @Test func nothingToMigrateOnAFreshInstall() {
        let store = SessionStore(store: MemoryStore())
        #expect(store.migrateLegacySession() == nil)
        #expect(store.accounts().isEmpty)
    }

    @Test func theSessionManagerReadsItsOwnAccount() async throws {
        let store = SessionStore(store: MemoryStore())
        try store.save(session("example.net", "ann@example.net", token: "TA"), for: "a")
        try store.save(session("example.org", "bob@example.org", token: "TB"), for: "b")
        let ma = SessionManager(store: store, accountId: "a", endpoints: OAuthEndpoints())
        let mb = SessionManager(store: store, accountId: "b", endpoints: OAuthEndpoints())
        #expect(try await ma.accessToken() == "TA")
        #expect(try await mb.accessToken() == "TB")
        await ma.forget()
        #expect(store.session("a") == nil)
        #expect(try await mb.accessToken() == "TB")
    }

    @MainActor @Test func theCopyAndTheOutboxFollowTheAccount() throws {
        let root = try Cache(inMemory: true)
        // 0.2.0's copy: unscoped keys, an outbox message without an account
        root.put(Cache.mailboxesKey, [Mailbox(name: "INBOX", role: "inbox", unseen: 3)])
        root.put(Cache.cursorKey, "c1")
        try root.enqueue(SendMailRequest(to: ["a@example.net"], subject: "waiting", text: "t"))
        root.adoptUnscoped(into: "m1")
        let mine = root.scoped("m1")
        #expect(mine.get(Cache.mailboxesKey, as: [Mailbox].self)?.value.first?.unseen == 3)
        #expect(mine.get(Cache.cursorKey, as: String.self)?.value == "c1")
        #expect(mine.outbox().map(\.subject) == ["waiting"])
        #expect(root.listCount == 2)
        // a second account sees none of it
        let other = root.scoped("m2")
        #expect(other.get(Cache.cursorKey, as: String.self) == nil)
        #expect(other.outbox().isEmpty)
        other.put(Cache.cursorKey, "c2")
        try other.enqueue(SendMailRequest(to: ["b@example.org"], subject: "theirs", text: "t"))
        #expect(mine.get(Cache.cursorKey, as: String.self)?.value == "c1")
        #expect(mine.listCount == 2 && other.listCount == 1)
        // a detach clears one account only
        other.clearAll()
        #expect(other.listCount == 0 && other.outbox().isEmpty)
        #expect(mine.listCount == 2 && mine.outbox().count == 1)
        // adopting again moves nothing more
        root.adoptUnscoped(into: "m3")
        #expect(root.scoped("m3").listCount == 0)
        root.clearAll()
    }
}

@Suite struct AccountLabelTests {
    @Test func fullWhenItFits() {
        #expect(AccountLabel.shorten("ann@example.net", toFit: 40) == "ann@example.net")
        #expect(AccountLabel.address(email: "ann@mail.example.net", baseDomain: "example.net") == "ann@example.net")
        #expect(AccountLabel.address(email: nil, baseDomain: "example.net") == "example.net")
    }

    @Test func shortenedAsTheRuleSays() {
        // 3 of the username, "..", "@", as much of the domain as fits, "..", its last 3
        #expect(AccountLabel.shorten("annabelle@examplesuite.org", toFit: 18) == "ann..@example..org")
        #expect(AccountLabel.shorten("annabelle@examplesuite.org", toFit: 18).count == 18)
        #expect(AccountLabel.shorten("annabelle@examplesuite.org", toFit: 13) == "ann..@ex..org")
        // only the username needs shortening
        #expect(AccountLabel.shorten("annabelle@example.org", toFit: 17) == "ann..@example.org")
    }

    @Test func veryNarrow() {
        #expect(AccountLabel.shorten("annabelle@examplesuite.org", toFit: 5) == "ann..@..org")
        #expect(AccountLabel.shorten("annabelle@examplesuite.org", toFit: 0) == "ann..@..org")
    }

    @Test func shortUsername() {
        #expect(AccountLabel.shorten("bo@examplesuite.org", toFit: 12) == "bo@exam..org")
        #expect(AccountLabel.shorten("bob@examplesuite.org", toFit: 12) == "bob@exa..org")
    }

    @Test func candidatesShrinkOneByOne() {
        let c = AccountLabel.candidates("annabelle@examplesuite.org")
        #expect(c.first == "annabelle@examplesuite.org")
        #expect(c.last == "ann..@..org")
        #expect(zip(c, c.dropFirst()).allSatisfy { $0.count > $1.count })
        #expect(c.contains("ann..@example..org"))
    }
}

@Suite struct UnreadAndPollTests {
    @Test func totalsAndOthers() {
        let t = UnreadTotals(unread: ["a": 3, "b": 4, "c": 0], active: "a")
        #expect(t.total == 7 && t.others == 4)
        #expect(UnreadTotals(unread: ["a": 3], active: "a").others == 0)
        #expect(UnreadTotals(unread: [:], active: nil).total == 0)
        #expect(UnreadTotals(unread: ["a": -1, "b": 2], active: "b").total == 2)
    }

    @Test func pollAllGoesOnPastAFailure() async {
        struct Down: Error {}
        let (new, failed) = await MultiPoll.run(["a", "b", "c"]) { id in
            if id == "b" { throw Down() }
            return [MailChange(uid: id == "a" ? 1 : 2, seen: false, from: "x", subject: "to \(id)")]
        }
        #expect(new.map(\.account) == ["a", "c"])
        #expect(new.map(\.change.uid) == [1, 2])
        #expect(failed == ["b"])
    }

    @Test func inboxUnseenFromChanges() throws {
        let c = try JSONCoding.decoder.decode(MailChanges.self, from: Data(#"{"cursor":"x","mailboxes":[{"name":"INBOX","unseen":5},{"name":"Junk","unseen":2}]}"#.utf8))
        #expect(MailPoll.inboxUnseen(c) == 5)
        var state = MailState()
        state.noteInboxUnread(5)
        #expect(state.inboxUnread == 5)
        state.folders = [Mailbox(name: "INBOX", role: "inbox", messages: 9, unseen: 1)]
        state.noteInboxUnread(4)
        #expect(state.inboxUnread == 4 && state.folders.count == 1)
    }

    @Test func notificationRouteRoundTrip() {
        let r = MailNotificationRoute(account: "a1", mailbox: "INBOX", uid: 42)
        let back = MailNotificationRoute(userInfo: r.userInfo as [AnyHashable: Any])
        #expect(back == r)
        #expect(r.identifier == "mail-a1-42")
        #expect(MailNotificationRoute(userInfo: ["mailbox": "INBOX", "uid": 1]) == nil)
        #expect(MailNotificationRoute(userInfo: ["account": "a", "uid": 7])?.mailbox == "INBOX")
    }
}
