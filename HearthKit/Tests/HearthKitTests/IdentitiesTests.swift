import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// The reply-from: the identities answer, the address a reply goes out from, the menu's search, a typed address,
/// the From kept with a draft and in the outbox; and the invite box's 0.117.0 words.
@Suite struct IdentitiesTests {
    static let answer = #"""
    {"default": "ann@example.com", "own_domain": "*@ann.example.com", "total": 4,
     "items": [{"address": "ann@example.com", "kind": "own", "name": "Ann", "default": true, "note": "your address", "identity": "ann@example.com"},
               {"address": "*@ann.example.com", "kind": "own-domain-pattern", "name": "Ann", "default": false, "note": "any address at ann.example.com", "identity": null},
               {"address": "sales@example.net", "kind": "alias", "name": "Ann", "default": false, "note": "an alias of yours", "identity": "sales@example.net"},
               {"address": "*@example.org", "kind": "catch-all-domain", "name": "Ann", "default": false, "note": "any address at example.org: its catch-all is yours", "identity": "ann@example.org"}],
     "rule": "you may send from ann@example.com, any address at ann.example.com, sales@example.net or any address at example.org"}
    """#

    var ids: MailIdentities {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try! d.decode(MailIdentities.self, from: Data(Self.answer.utf8))
    }

    @Test func decodesTheAnswer() {
        let i = ids
        #expect(i.default == "ann@example.com" && i.ownDomain == "*@ann.example.com" && i.total == 4 && i.items.count == 4)
        #expect(i.items[0].isDefault == true && i.items[0].kind == "own")
        #expect(i.items[1].isPattern && i.items[1].patternDomain == "ann.example.com" && i.items[1].identity == nil)
        #expect(i.items[3].identity == "ann@example.org" && i.items[3].patternDomain == "example.org")
        #expect(i.rule?.hasPrefix("you may send from") == true)
    }

    @Test func addressHeaderForms() {
        #expect(ReplyFrom.addresses(in: "ann@example.com") == ["ann@example.com"])
        #expect(ReplyFrom.addresses(in: "Ann <ann@example.com>") == ["ann@example.com"])
        #expect(ReplyFrom.addresses(in: #""Doe, Ann" <ann@example.com>, bob@x.org"#) == ["ann@example.com", "bob@x.org"])
        #expect(ReplyFrom.addresses(in: "<ann@example.com>") == ["ann@example.com"])
        #expect(ReplyFrom.addresses(in: "ann@example.com (Ann Doe), Bob <bob@x.org>; c@y.org") == ["ann@example.com", "bob@x.org", "c@y.org"])
        #expect(ReplyFrom.addresses(in: "undisclosed-recipients:;").isEmpty)
        #expect(ReplyFrom.addresses(in: nil).isEmpty)
    }

    @Test func matchesPlainMaskedAliasCatchAll() {
        let i = ids
        #expect(ReplyFrom.matches("ann@example.com", i))
        #expect(ReplyFrom.matches("ANN@Example.COM", i))
        #expect(ReplyFrom.matches("shop-7f3@ann.example.com", i))          // masked, made up
        #expect(ReplyFrom.matches("Sales@Example.net", i))                  // alias
        #expect(ReplyFrom.matches("anything@example.org", i))               // catch-all domain
        #expect(!ReplyFrom.matches("other@example.net", i))
        #expect(!ReplyFrom.matches("ann@sub.ann.example.com", i))           // not the own domain itself
        #expect(!ReplyFrom.matches("bob@example.com", i))
        #expect(!ReplyFrom.matches("not an address", i))
    }

    @Test func aReplyGoesOutFromTheAddressItCameTo() {
        let i = ids
        // plain
        #expect(ReplyFrom.pick(to: "Ann <ann@example.com>", cc: nil, identities: i, fallback: "x") == "ann@example.com")
        // masked, among others, display names and case kept as written
        #expect(ReplyFrom.pick(to: #""Shop" <news@shop.example>, "Ann (masked)" <Shop-7F3@Ann.Example.com>"#, cc: nil, identities: i, fallback: nil) == "Shop-7F3@Ann.Example.com")
        // alias in Cc
        #expect(ReplyFrom.pick(to: "team@lists.example", cc: "Sales <SALES@example.net>", identities: i, fallback: nil) == "SALES@example.net")
        // catch-all
        #expect(ReplyFrom.pick(to: "whatever@example.org", cc: nil, identities: i, fallback: nil) == "whatever@example.org")
        // the envelope's first, then To
        #expect(ReplyFrom.pick(originalTo: "sales@example.net", to: "ann@example.com", cc: nil, identities: i, fallback: nil) == "sales@example.net")
        #expect(ReplyFrom.pick(to: "list@lists.example", cc: nil, deliveredTo: "ann-x@ann.example.com", identities: i, fallback: nil) == "ann-x@ann.example.com")
        // none: the account's own
        #expect(ReplyFrom.pick(to: "list@lists.example", cc: "bob@example.com", identities: i, fallback: "fallback@x.org") == "ann@example.com")
        #expect(ReplyFrom.pick(to: "list@lists.example", cc: nil, identities: nil, fallback: "ann@example.com") == "ann@example.com")
    }

    @Test func replyAllLeavesTheAccountOut() {
        let r = ReplyFrom.replyAll(sender: "bob@x.org", to: #"Ann <shop-1@ann.example.com>, "Carol, C" <carol@y.org>, BOB@x.org"#,
                                   cc: "sales@example.net, dave@z.org, carol@Y.org", identities: ids)
        #expect(r.to == ["bob@x.org", "carol@y.org"])
        #expect(r.cc == ["dave@z.org"])
    }

    @Test func withoutTheListTheOwnDomainStillCounts() {
        let f = MailIdentities.fallback(email: "app-ios@mailmasker.test")!
        #expect(f.default == "app-ios@mailmasker.test" && f.ownDomain == "*@app-ios.mailmasker.test")
        #expect(ReplyFrom.pick(to: "x@app-ios.mailmasker.test", cc: nil, identities: f, fallback: nil) == "x@app-ios.mailmasker.test")
        #expect(ReplyFrom.pick(to: "x@elsewhere.test", cc: nil, identities: f, fallback: nil) == "app-ios@mailmasker.test")
        #expect(MailIdentities.fallback(email: nil) == nil && MailIdentities.fallback(email: "nobody") == nil)
    }

    @Test func theMenuSearches() {
        var items = ids.items
        for n in 0..<1600 { items.append(MailIdentity(address: "alias\(n)@example.net", kind: "alias", identity: "alias\(n)@example.net")) }
        #expect(ReplyFrom.filter(items, "").count == 1604)
        #expect(ReplyFrom.filter(items, "ALIAS159").map(\.address) == ([159] + Array(1590...1599)).map { "alias\($0)@example.net" })
        #expect(ReplyFrom.filter(items, "catch-all").map(\.address) == ["*@example.org"])
        #expect(ReplyFrom.filter(items, "ann@example.org").map(\.address) == ["*@example.org"])
    }

    @Test @MainActor func theFromStaysWithTheOutboxAndTheDraft() throws {
        let cache = try Cache(inMemory: true).scoped("a")
        try cache.enqueue(SendMailRequest(to: ["b@x.org"], subject: "s", text: "t", from: "shop@ann.example.com", inReplyTo: "<1@x>"))
        #expect(cache.outbox().first?.from == "shop@ann.example.com")
        #expect(cache.outbox().first?.request.from == "shop@ann.example.com")
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
        let body = try JSONSerialization.jsonObject(with: e.encode(DraftSaveRequest(uid: 3, to: ["b@x.org"], cc: [], bcc: [], subject: "s", text: "t", from: "sales@example.net", inReplyTo: nil))) as? [String: Any]
        #expect(body?["from"] as? String == "sales@example.net")
        cache.put(Cache.identitiesKey, ids)
        #expect(cache.get(Cache.identitiesKey, as: MailIdentities.self)?.value.items.count == 4)
    }

    // MARK: the invite box, hearthd 0.117.0

    @Test func inviteWordsOfTheWindow() throws {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        let unlimited = try d.decode(InviteStatus.self, from: Data(#"{"open": true, "left": 999, "quota": 999, "used": 2, "unlimited": true, "limit": null, "window_days": 30, "next_free_in_days": null, "next_free_at": null, "items": [], "total": 0}"#.utf8))
        #expect(unlimited.isUnlimited && unlimited.left == 999 && unlimited.limit == nil && unlimited.windowDays == 30)
        #expect(InviteBox.words(unlimited) == "Invites: unlimited" && InviteBox.badge(unlimited) == "∞")
        #expect(!InviteBox.words(unlimited).contains("999"))
        // a send keeps it unlimited
        let after = InviteBox.after(unlimited, sent: InviteSendResult(left: 999))
        #expect(after.open && InviteBox.words(after) == "Invites: unlimited")
        let none = try d.decode(InviteStatus.self, from: Data(#"{"open": false, "left": 0, "quota": 5, "used": 5, "unlimited": false, "limit": 5, "window_days": 30, "next_free_in_days": 3, "next_free_at": "2026-12-31T10:00:00Z", "reason": "You have no invites left. Next invite in 3 days."}"#.utf8))
        #expect(none.limit == 5 && none.nextFreeAt == "2026-12-31T10:00:00Z")
        #expect(InviteBox.words(none) == "Next invite in 3 days")
        var one = none; one.nextFreeInDays = 1
        #expect(InviteBox.words(one) == "Next invite in 1 day")
        let open = try d.decode(InviteStatus.self, from: Data(#"{"open": true, "left": 3, "unlimited": false, "limit": 5, "window_days": 30, "next_free_in_days": null}"#.utf8))
        #expect(InviteBox.words(open) == "You have 3 invites left" && InviteBox.badge(open) == "3")
        // an older suite: none of the fields
        let old = try d.decode(InviteStatus.self, from: Data(#"{"open": false, "left": 0, "quota": 5, "used": 5, "reason": "You have no invites left."}"#.utf8))
        #expect(old.unlimited == nil && old.nextFreeInDays == nil && InviteBox.words(old) == "No invites left")
        // a new account's wait comes first
        #expect(InviteBox.words(InviteStatus(open: false, left: 0, opensInDays: 9, nextFreeInDays: 2)) == "Invites open in 9 days")
        // kept in the copy with the new fields
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
        let back = try d.decode(InviteStatus.self, from: e.encode(none))
        #expect(back == none)
    }
}

extension NetworkTests {
    @Test func identitiesAndARefusedFrom() async throws {
        StubProtocol.reset { req, body in
            switch (req.httpMethod ?? "GET", req.url!.path) {
            case ("GET", "/api/v1/mail/identities"):
                return (200, [:], json(IdentitiesTests.answer))
            case ("POST", "/api/v1/mail/send"):
                let sent = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]
                if sent?["from"] as? String == "x@example.info" {
                    return (400, [:], json(#"{"error": "'x@example.info' is not one of your addresses: you may send only from ann@example.com, any address at ann.example.com, sales@example.net or any address at example.org (mail-identities lists them)"}"#))
                }
                return (202, [:], json(#"{"message_id": "<1@x>", "from": "shop@ann.example.com"}"#))
            default:
                return (404, [:], json(#"{"error": "no such ability"}"#))
            }
        }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        let i = try await api.mailIdentities()
        #expect(i.items.count == 4)
        let ok = try await api.mailSend(SendMailRequest(to: ["b@x.org"], subject: "s", text: "t", from: "shop@ann.example.com"))
        #expect(ok.from == "shop@ann.example.com")
        do {
            _ = try await api.mailSend(SendMailRequest(to: ["b@x.org"], subject: "s", text: "t", from: "x@example.info"))
            Issue.record("a foreign From was accepted")
        } catch let e as APIError {
            #expect(e.status == 400 && e.message.hasPrefix("'x@example.info' is not one of your addresses: you may send only from"))
        }
    }
}
