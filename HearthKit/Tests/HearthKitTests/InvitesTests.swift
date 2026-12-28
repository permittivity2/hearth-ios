import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// The invite box's words and rules (the same as the suite's own header) and its three calls.
@Suite struct InviteBoxTests {
    func decode<T: Decodable>(_ s: String, as: T.Type) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(s.utf8))
    }

    @Test func decodesTheIndexAnswer() throws {
        let s = try decode(#"{"open": true, "left": 4, "quota": 5, "used": 1, "opens_in_days": null, "reason": null, "items": [{"invite_id": 3, "address": "friend@example.org", "status": "accepted", "created_at": "2026-12-27T10:00:00Z", "expires_at": "2027-01-10T10:00:00Z", "accepted_at": "2026-12-27T12:00:00Z", "account": "friend@example.com"}], "total": 1}"#, as: InviteStatus.self)
        #expect(s.open && s.left == 4 && s.quota == 5 && s.used == 1 && s.opensInDays == nil)
        #expect(s.items?.first?.inviteId == 3 && s.items?.first?.status == "accepted" && s.items?.first?.account == "friend@example.com")
        let frozen = try decode(#"{"open": false, "left": 5, "quota": 5, "used": 0, "opens_in_days": 12, "reason": "Invites open in 12 days.", "items": [], "total": 0}"#, as: InviteStatus.self)
        #expect(!frozen.open && frozen.opensInDays == 12)
        // an older answer with 0/1
        #expect(try decode(#"{"open": 1, "left": 2}"#, as: InviteStatus.self).open)
    }

    @Test func wordsAsTheHeaderSaysThem() {
        #expect(InviteBox.words(InviteStatus(open: true, left: 5)) == "You have 5 invites left")
        #expect(InviteBox.words(InviteStatus(open: true, left: 1)) == "You have 1 invite left")
        #expect(InviteBox.words(InviteStatus(open: false, left: 5, opensInDays: 12, reason: "Invites open in 12 days.")) == "Invites open in 12 days")
        #expect(InviteBox.words(InviteStatus(open: false, left: 5, opensInDays: 1)) == "Invites open in 1 day")
        #expect(InviteBox.words(InviteStatus(open: false, left: 0, reason: "You have no invites left.")) == "No invites left")
        #expect(InviteBox.words(InviteStatus(open: false, left: 3, reason: "Your account is limited: no invites while it lasts.")) == "Invites are paused")
    }

    @Test func sentenceAndBadge() {
        let frozen = InviteStatus(open: false, left: 5, opensInDays: 12, reason: "Invites open in 12 days.")
        #expect(InviteBox.sentence(frozen) == "Invites open in 12 days.")
        #expect(InviteBox.sentence(InviteStatus(open: true, left: 2, reason: "x")) == nil)
        #expect(InviteBox.sentence(InviteStatus(open: false, left: 0, reason: "  ")) == nil)
        #expect(InviteBox.badge(InviteStatus(open: true, left: 2)) == "2")
        #expect(InviteBox.badge(frozen) == nil)
    }

    @Test func addressesAndTheButton() {
        for good in ["jeff20170316@gmail.com", " a@b.co ", "x.y+z@sub.example.org"] { #expect(InviteBox.looksLikeAddress(good), "\(good)") }
        for bad in ["", "jeff", "@gmail.com", "a@b", "a@.com", "a@com.", "a b@c.de", "a@b@c.de"] { #expect(!InviteBox.looksLikeAddress(bad), "\(bad)") }
        #expect(InviteBox.canSend(InviteStatus(open: true, left: 1), address: "a@b.co"))
        #expect(!InviteBox.canSend(InviteStatus(open: true, left: 1), address: "a@b"))
        #expect(!InviteBox.canSend(InviteStatus(open: false, left: 5, opensInDays: 12), address: "a@b.co"))
        #expect(!InviteBox.canSend(nil, address: "a@b.co"))
    }

    @Test func countAfterASend() {
        let s = InviteStatus(open: true, left: 2, quota: 5, used: 3)
        let one = InviteBox.after(s, sent: InviteSendResult(inviteId: 9, address: "a@b.co", left: 1))
        #expect(one.open && one.left == 1 && one.used == 4)
        #expect(InviteBox.words(one) == "You have 1 invite left")
        let none = InviteBox.after(one, sent: InviteSendResult(left: 0))
        #expect(!none.open && none.left == 0 && InviteBox.words(none) == "No invites left")
        #expect(InviteBox.sentWords(InviteSendResult(address: "a@b.co", left: 1), to: "A@B.co") == "Invite sent to a@b.co.")
        #expect(InviteBox.sentWords(InviteSendResult(mailed: false, left: 1, mailError: "relay refused", link: "https://x/invite/t"), to: "a@b.co").contains("did not go out (relay refused)"))
    }

    @Test func theIndexListsTheBox() {
        #expect(AbilityIndex(abilities: [Ability(id: "invites", path: "/api/v1/invites"), Ability(id: "invite-send", method: "POST", path: "/api/v1/invites")]).hasInvites)
        #expect(!AbilityIndex(abilities: [Ability(id: "invites", path: "/api/v1/invites")]).hasInvites)
    }

    @Test @MainActor func keptPerAccount() throws {
        let root = try Cache(inMemory: true)
        root.scoped("a").put(Cache.invitesKey, InviteStatus(open: true, left: 4))
        root.scoped("b").put(Cache.invitesKey, InviteStatus(open: false, left: 5, opensInDays: 12))
        #expect(root.scoped("a").get(Cache.invitesKey, as: InviteStatus.self)?.value.left == 4)
        #expect(root.scoped("b").get(Cache.invitesKey, as: InviteStatus.self)?.value.open == false)
    }
}

extension NetworkTests {
    @Test func invitesListSendAndRevoke() async throws {
        StubProtocol.reset { req, body in
            switch (req.httpMethod ?? "GET", req.url!.path) {
            case ("GET", "/api/v1/invites"):
                return (200, [:], json(#"{"open": true, "left": 2, "quota": 5, "used": 3, "opens_in_days": null, "reason": null, "items": [], "total": 0}"#))
            case ("POST", "/api/v1/invites"):
                let sent = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: String]
                if sent?["address"] == "taken@example.com" {
                    return (409, [:], json(#"{"error": "Someone has invited taken@example.com (or an address like it) already."}"#))
                }
                #expect(sent?["address"] == "friend@example.com")
                return (201, [:], json(#"{"invite_id": 4, "address": "friend@example.com", "mailed": true, "left": 1, "expires_at": "2027-01-10T10:00:00Z"}"#))
            case ("DELETE", "/api/v1/invites/4"):
                return (200, [:], json(#"{"invite_id": 4, "withdrawn": true}"#))
            default:
                return (404, [:], json(#"{"error": "no such ability"}"#))
            }
        }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        let s = try await api.invites()
        #expect(s.open && s.left == 2)
        let r = try await api.inviteSend(address: "  friend@example.com ")
        #expect(r.inviteId == 4 && r.left == 1 && r.mailed)
        do {
            _ = try await api.inviteSend(address: "taken@example.com")
            Issue.record("a taken address was accepted")
        } catch let e as APIError {
            #expect(e.status == 409 && e.message.hasPrefix("Someone has invited taken@example.com"))
        }
        try await api.inviteRevoke(id: 4)
        #expect(StubProtocol.requests.last?.httpMethod == "DELETE")
    }

    @Test func aFrozenAccountIsRefusedInWords() async throws {
        StubProtocol.reset { _, _ in (403, [:], json(#"{"error": "Invites open in 12 days."}"#)) }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        await #expect(throws: APIError(status: 403, message: "Invites open in 12 days.", details: ["error": .string("Invites open in 12 days.")])) {
            try await api.inviteSend(address: "friend@example.com")
        }
    }
}
