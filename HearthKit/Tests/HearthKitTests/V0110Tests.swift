import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// 0.11.0: recipient suggestions in To, Cc and Bcc -- one suggester over the suite's answer (mail-recipients, or
/// contacts-list and the app's copy of Sent), the contacts imported into the app and, when Settings allows it, the
/// phone's own contacts.
struct V0110Tests {
    static let now = ISO8601DateFormatter().date(from: "2026-12-30T12:00:00Z")!
    static let ids = MailIdentities(default: "ann@example.com", ownDomain: "*@ann.example.com",
                                    items: [MailIdentity(address: "ann@example.com", kind: "own", isDefault: true, identity: "ann@example.com"),
                                            MailIdentity(address: "*@ann.example.com", kind: "own-domain-pattern", identity: nil),
                                            MailIdentity(address: "shop@example.com", kind: "alias", identity: "shop@example.com")])
    var s: RecipientSuggester { RecipientSuggester(identities: Self.ids, account: "ann@example.com", now: Self.now) }

    func days(_ n: Double) -> Date { Self.now.addingTimeInterval(-n * 86400) }

    // MARK: the field's text

    @Test func theTokenBeingTyped() {
        #expect(RecipientField.currentToken("") == "")
        #expect(RecipientField.currentToken("bo") == "bo")
        #expect(RecipientField.currentToken("a@x.org, bo") == "bo")
        #expect(RecipientField.currentToken("a@x.org;  Bo B") == "Bo B")
        #expect(RecipientField.currentToken("a@x.org, ") == "")
    }

    @Test func acceptingReplacesTheTokenOnly() {
        #expect(RecipientField.accept("bob@x.org", in: "bo") == "bob@x.org, ")
        #expect(RecipientField.accept("bob@x.org", in: "a@x.org, bo") == "a@x.org, bob@x.org, ")
        #expect(RecipientField.accept("bob@x.org", in: "a@x.org;bo") == "a@x.org; bob@x.org, ")
        #expect(RecipientField.entered("a@x.org, Bob <B@x.org>, ca") == ["a@x.org", "b@x.org"])
        #expect(RecipientField.entered("ca") == [])
    }

    @Test func namesOfAHeader() {
        let m = ReplyFrom.mailboxes(in: #""Doe, Jane" <jane@x.org>, bob@y.org, Carl <carl@z.org>"#)
        #expect(m.map(\.address) == ["jane@x.org", "bob@y.org", "carl@z.org"])
        #expect(m.map(\.name) == ["Doe, Jane", nil, "Carl"])
        // the old answer is the same
        #expect(ReplyFrom.addresses(in: #""Doe, Jane" <jane@x.org>, bob@y.org"#) == ["jane@x.org", "bob@y.org"])
    }

    // MARK: matching and ranking

    @Test func matchTiers() {
        #expect(RecipientSuggester.match("bo", name: "Bob Builder", address: "bob@x.org") == 0)
        #expect(RecipientSuggester.match("bui", name: "Bob Builder", address: "bob@x.org") == 1)
        #expect(RecipientSuggester.match("smith", name: nil, address: "jane.smith@x.org") == 1)
        #expect(RecipientSuggester.match("ilde", name: "Bob Builder", address: "bob@x.org") == 2)
        #expect(RecipientSuggester.match("zz", name: "Bob Builder", address: "bob@x.org") == nil)
        // accents and case aside
        #expect(RecipientSuggester.match(RecipientSuggester.fold("INE"), name: "Inès Jacquet", address: "ines@x.fr") == 0)
    }

    @Test func rankingIsDeterministic() {
        let c: [RecipientCandidate] = [
            RecipientCandidate(name: "Zed Phone", address: "zed@phone.example", source: .phone),
            RecipientCandidate(name: "Al Plain", address: "al@x.org", source: .contact),
            RecipientCandidate(name: "Amy Star", address: "amy@x.org", source: .contact, starred: true),
            RecipientCandidate(name: "Abe Often", address: "abe@x.org", source: .recent, uses: 9, lastUsed: days(1)),
            RecipientCandidate(name: "Ada Once", address: "ada@x.org", source: .recent, uses: 1, lastUsed: days(300)),
            RecipientCandidate(name: "Ann Phone", address: "ann.p@phone.example", source: .phoneLive),
            RecipientCandidate(name: "Xavier", address: "xavier@a.org", source: .contact),   // the domain: a word
        ]
        let got = s.suggest("a", from: c).map(\.address)
        // the address/name prefix tier: starred, then frequency x recency, then the plain ones (the phone-only last),
        // then the word tier
        #expect(got == ["amy@x.org", "abe@x.org", "ada@x.org", "al@x.org", "ann.p@phone.example", "xavier@a.org"])
        // the same input in another order: the same answer
        #expect(s.suggest("a", from: c.reversed()).map(\.address) == got)
    }

    @Test func frequencyTimesRecency() {
        // 4 uses a year ago weigh less than 2 uses yesterday
        #expect(s.score(uses: 2, lastUsed: days(1)) > s.score(uses: 4, lastUsed: days(365)))
        #expect(s.score(uses: 0, lastUsed: nil) == 0)
        #expect(abs(s.score(uses: 2, lastUsed: days(30)) - 1) < 0.0001)
    }

    @Test func mergedByAddressBestSourceFirst() {
        let c: [RecipientCandidate] = [
            RecipientCandidate(name: nil, address: "BOB@x.org", source: .phone),
            RecipientCandidate(name: "Bobby", address: "bob@x.org", source: .recent, uses: 3, lastUsed: days(2)),
            RecipientCandidate(name: "Bob Builder", address: "bob@X.org", source: .contact, starred: true),
        ]
        let got = s.suggest("bo", from: c)
        #expect(got.count == 1)
        #expect(got[0].name == "Bob Builder")
        #expect(got[0].source == .contact)
        #expect(got[0].sources == [.contact, .recent, .phone])
        #expect(got[0].starred && got[0].uses == 3)
        #expect(!got[0].phoneOnly)
    }

    @Test func neverTheAccountsOwnAddresses() {
        let c: [RecipientCandidate] = [
            RecipientCandidate(address: "ann@example.com", source: .recent, uses: 5),
            RecipientCandidate(address: "Shop-7F3@ann.example.com", source: .recent, uses: 5),
            RecipientCandidate(address: "shop@example.com", source: .contact),
            RecipientCandidate(address: "anna@example.org", source: .contact),
        ]
        #expect(s.suggest("an", from: c).map(\.address) == ["anna@example.org"])
        #expect(s.suggest("sh", from: c).isEmpty)
        // with no identities copy: the account's address and its own domain are still known
        let bare = RecipientSuggester(identities: nil, account: "ann@example.com", now: Self.now)
        #expect(bare.suggest("s", from: c).map(\.address) == ["shop@example.com"])
    }

    @Test func notOneAlreadyEnteredNorANonAddress() {
        let c = [RecipientCandidate(address: "bob@x.org", source: .contact), RecipientCandidate(address: "bobby@x.org", source: .contact),
                 RecipientCandidate(name: "Bob no mail", address: "bob", source: .phone)]
        #expect(s.suggest("bob", from: c, excluding: ["BOB@x.org"]).map(\.address) == ["bobby@x.org"])
        #expect(s.suggest("", from: c).isEmpty)
        #expect(s.suggest("   ", from: c).isEmpty)
    }

    @Test func limitKeepsTheBest() {
        let c = (1...20).map { RecipientCandidate(address: String(format: "p%02d@x.org", $0), source: .recent, uses: $0, lastUsed: days(1)) }
        let got = RecipientSuggester(identities: nil, account: nil, now: Self.now, limit: 3).suggest("p", from: c)
        #expect(got.map(\.address) == ["p20@x.org", "p19@x.org", "p18@x.org"])
    }

    // MARK: the sources

    @Test func recentsFromTheSentCopy() {
        var a = MailHeader(uid: 1, to: "Bob <bob@x.org>, carl@y.org", date: "2026-12-01T10:00:00Z"); a.cc = "Dee <dee@z.org>"
        let b = MailHeader(uid: 2, to: "Robert <BOB@x.org>", date: "2026-12-20T10:00:00Z")
        var c = MailHeader(uid: 3, to: "carl@y.org", date: "Mon, 28 Dec 2026 10:00:00 +0000"); c.bcc = "eve@q.org"
        let r = RecipientSuggester.recents(fromSent: [a, b, c])
        #expect(r.map(\.address) == ["bob@x.org", "carl@y.org", "dee@z.org", "eve@q.org"])
        let bob = r[0]
        #expect(bob.uses == 2 && bob.name == "Robert" && bob.source == .recent)
        #expect(bob.lastUsed == ISO8601DateFormatter().date(from: "2026-12-20T10:00:00Z"))
        #expect(r[1].uses == 2 && r[1].lastUsed == ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z"))
    }

    @Test func candidatesOfEachSource() {
        let list = MailRecipientList(items: [MailRecipient(name: "Bob", address: "bob@x.org", source: "contact", contactId: "7", label: "work"),
                                             MailRecipient(name: nil, address: "carl@y.org", source: "recent", lastUsed: "2026-12-29T10:00:00Z", uses: 4)])
        let r = RecipientSuggester.candidates(list)
        #expect(r[0].source == .contact && r[0].label == "work")
        #expect(r[1].source == .recent && r[1].uses == 4 && r[1].lastUsed != nil)
        let cards = [Contact(uid: "a", name: "Ann Other", emails: [ContactValue(value: "ann@o.org", type: "home"), ContactValue(value: "ann@work.org", type: "work")], starred: true)]
        let k = RecipientSuggester.candidates(cards)
        #expect(k.map(\.address) == ["ann@o.org", "ann@work.org"] && k.allSatisfy { $0.starred && $0.source == .contact })
        let local = [LocalContact(id: "1", name: "", org: "Here Inc", emails: ["desk@here.example"]), LocalContact(id: "2", name: "No Mail")]
        let p = RecipientSuggester.candidates(local, live: false)
        #expect(p.count == 1 && p[0].name == "Here Inc" && p[0].source == .phone)
        #expect(RecipientSuggester.candidates(local, live: true)[0].source == .phoneLive)
    }

    @Test func theSuitesAnswerDecodes() throws {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        let j = #"{"items": [{"name": "Bob", "address": "bob@x.org", "source": "contact", "last_used": null, "contact_id": 12, "label": "work"}, {"name": null, "address": "c@y.org", "source": "recent", "last_used": "2026-12-29T10:00:00Z", "contact_id": null}], "total": 2, "q": "b"}"#
        let l = try d.decode(MailRecipientList.self, from: Data(j.utf8))
        #expect(l.items.count == 2 && l.total == 2 && l.q == "b")
        #expect(l.items[0].contactId == "12" && l.items[0].label == "work")
        #expect(l.items[1].lastUsed == "2026-12-29T10:00:00Z" && l.items[1].name == nil)
    }

    @Test func abilityFlags() {
        #expect(!AbilityIndex().hasMailRecipients)
        #expect(AbilityIndex(abilities: [Ability(id: "mail-recipients", path: "/api/v1/mail/recipients", params: ["q", "limit"])]).hasMailRecipients)
        #expect(AbilityIndex(abilities: [Ability(id: "contacts-list", path: "/api/v1/contacts")]).hasContactsList)
    }

    @Test func theSessionCacheIsPerAccountAndText() {
        let cache = RecipientAnswerCache()
        cache.put("a", "Bo", [RecipientCandidate(address: "bob@x.org", source: .contact)])
        #expect(cache.get("a", "bo")?.count == 1)
        #expect(cache.get("b", "bo") == nil)
        cache.clear()
        #expect(cache.get("a", "bo") == nil)
    }
}

extension NetworkTests {
    /// mail-recipients sends only the typed text and the limit.
    @Test func mailRecipientsSendsOnlyTheTypedText() async throws {
        StubProtocol.reset { req, _ in
            #expect(req.httpMethod == "GET")
            #expect(req.url!.path == "/api/v1/mail/recipients")
            let q = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            #expect(q.map(\.name).sorted() == ["limit", "q"])
            #expect(q.first { $0.name == "q" }?.value == "an d")
            return (200, ["Content-Type": "application/json"], json(#"{"items": [{"name": "Ann", "address": "ann@x.org", "source": "contact"}], "total": 1, "q": "an d"}"#))
        }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("tok"), session: StubProtocol.session()))
        let l = try await api.mailRecipients(q: "an d", limit: 20)
        #expect(l.items.first?.address == "ann@x.org")
        #expect(StubProtocol.requests.count == 1)
    }
}
