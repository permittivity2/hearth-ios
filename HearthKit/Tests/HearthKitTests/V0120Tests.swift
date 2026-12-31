import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// 0.12.0: the phone's contacts imported into the Hearth address book -- one UID per phone card, vCards in batches to
/// contacts-import, an update for a card that changed since, a ledger so a second import sends only what changed.
struct V0120Tests {
    func card(_ id: String, _ given: String, _ family: String, _ email: String? = nil) -> PhoneCard {
        PhoneCard(id: id, given: given, family: family, emails: email.map { [ContactValue(value: $0, type: "home")] } ?? [], container: "iCloud")
    }

    @Test func theUidIsTheSameForTheSameCard() {
        let a = PhoneImport.uid(for: "410FE041-5C4E-48DA-B4DE-04C15EA3DBAC:ABPerson")
        #expect(a == PhoneImport.uid(for: "410FE041-5C4E-48DA-B4DE-04C15EA3DBAC:ABPerson"))
        #expect(a != PhoneImport.uid(for: "other"))
        #expect(a.hasPrefix("ios-") && a.count == 36)
    }

    @Test func aVCardWithEverything() {
        var c = card("p1", "Ann", "Other", "ann@x.org")
        c.org = "Example, Inc"; c.title = "Boss"; c.nickname = "Annie"
        c.tels = [ContactValue(value: "+1 555 0100", type: "cell")]
        c.addresses = [ContactAddress(type: "home", street: "1 Main St\nFlat 2", city: "Springfield", code: "62701", country: "USA")]
        c.birthday = "--04-02"
        c.photo = Data([0xFF, 0xD8, 0xFF])
        let v = PhoneImport.vcard(c)
        #expect(v.hasPrefix("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ios-"))
        #expect(v.contains("FN:Ann Other\r\n"))
        #expect(v.contains("N:Other;Ann;;;\r\n"))
        #expect(v.contains("ORG:Example\\, Inc\r\n"))
        #expect(v.contains("EMAIL;TYPE=HOME:ann@x.org\r\n"))
        #expect(v.contains("TEL;TYPE=CELL:+1 555 0100\r\n"))
        #expect(v.contains("ADR;TYPE=HOME:;;1 Main St\\nFlat 2;Springfield;;62701;USA\r\n"))
        #expect(v.contains("BDAY:--04-02\r\n"))
        #expect(!v.contains("PHOTO"), "photos are off unless chosen")
        #expect(PhoneImport.vcard(c, photos: true).contains("PHOTO;ENCODING=b;TYPE=JPEG:/9j/"))
        #expect(v.hasSuffix("END:VCARD\r\n"))
    }

    @Test func thePlanSendsOnlyWhatChanged() {
        let a = card("a", "Ann", "Other", "ann@x.org"), b = card("b", "Bob", "B", "bob@x.org"), empty = PhoneCard(id: "e")
        var ledger: [String: String] = [:]
        var p = PhoneImport.plan([a, b, empty], ledger: ledger)
        #expect(p.new.map(\.id) == ["a", "b"] && p.changed.isEmpty && p.unchanged == 0, "a card with nothing in it is left out")
        ledger[PhoneImport.uid(for: "a")] = PhoneImport.fingerprint(a)
        ledger[PhoneImport.uid(for: "b")] = PhoneImport.fingerprint(b)
        p = PhoneImport.plan([a, b], ledger: ledger)
        #expect(p.new.isEmpty && p.changed.isEmpty && p.unchanged == 2)
        var b2 = b; b2.emails.append(ContactValue(value: "bob@work.org", type: "work"))
        p = PhoneImport.plan([a, b2], ledger: ledger)
        #expect(p.changed.map(\.id) == ["b"] && p.unchanged == 1)
        // photos chosen later: the cards with a photo change
        var a2 = a; a2.photo = Data([1, 2, 3])
        #expect(PhoneImport.plan([a2], ledger: [PhoneImport.uid(for: "a"): PhoneImport.fingerprint(a2)], photos: true).changed.count == 1)
    }

    @Test func theLedgerIsKeptPerAccount() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let l1 = ImportLedger(account: "acc-1", folder: dir), l2 = ImportLedger(account: "acc-2", folder: dir)
        try l1.record(["u1": "f1"]); try l1.record(["u2": "f2"])
        #expect(l1.load() == ["u1": "f1", "u2": "f2"])
        #expect(l2.load().isEmpty)
        l1.removeAll()
        #expect(l1.load().isEmpty)
    }

    @Test func aLocalContactBecomesACard() {
        let c = LocalContact(id: "x", name: "Pat Phone Only", org: "Here", emails: ["pat@p.example"], phones: ["+1 555"]).asPhoneCard
        #expect(c.given == "Pat" && c.family == "Phone Only" && c.org == "Here" && c.emails.first?.value == "pat@p.example" && c.tels.count == 1)
    }

    @Test func matchesForThePreviewSearch() {
        let c = card("a", "Inès", "Jacquet", "ines@x.fr")
        #expect(c.matches("ines") && c.matches("JACQ") && c.matches("x.fr") && !c.matches("bob"))
        #expect(c.matches(""))
    }
}

extension NetworkTests {
    /// The import: new cards as vCards in batches, a changed one by contacts-update, one the suite lost imported again;
    /// the ledger then makes a second run send nothing.
    @Test func phoneImportBatchesUpdatesAndResumes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ledger = ImportLedger(account: "a", folder: dir)
        var cards = (1...5).map { PhoneCard(id: "c\($0)", given: "P\($0)", emails: [ContactValue(value: "p\($0)@x.org")]) }
        nonisolated(unsafe) var imports: [Int] = []
        nonisolated(unsafe) var patches: [String] = []
        StubProtocol.reset { req, body in
            switch (req.httpMethod ?? "", req.url!.path) {
            case ("POST", "/api/v1/contacts/import"):
                let text = (try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any])?["text"] as? String ?? ""
                let n = text.components(separatedBy: "BEGIN:VCARD").count - 1
                imports.append(n)
                return (200, ["Content-Type": "application/json"], json(#"{"ok": true, "cards": \#(n), "added": \#(n), "existed": 0, "failed": 0}"#))
            case ("PATCH", let p):
                patches.append(p)
                if p.hasSuffix(PhoneImport.uid(for: "c2")) { return (404, ["Content-Type": "application/json"], json(#"{"error": "no such contact"}"#)) }
                return (200, ["Content-Type": "application/json"], json(#"{"uid": "x"}"#))
            default: return (404, [:], json("{}"))
            }
        }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("tok"), session: StubProtocol.session()))
        var r = try await PhoneImport.run(PhoneImport.plan(cards, ledger: ledger.load()), api: api, ledger: ledger, batch: 2)
        #expect(imports == [2, 2, 1] && r.added == 5 && r.done == 5 && r.total == 5)
        #expect(PhoneImport.plan(cards, ledger: ledger.load()).unchanged == 5)
        // two change on the phone: c1 is updated, c2 was deleted for good on the suite and goes in again
        cards[0].family = "Changed"; cards[1].family = "Changed"
        imports = []
        r = try await PhoneImport.run(PhoneImport.plan(cards, ledger: ledger.load()), api: api, ledger: ledger, batch: 2)
        #expect(patches.count == 2 && r.updated == 1 && imports == [1] && r.added == 1 && r.unchanged == 3)
        #expect(PhoneImport.plan(cards, ledger: ledger.load()).unchanged == 5)
        ledger.removeAll()
    }
}
