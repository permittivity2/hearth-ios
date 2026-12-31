import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// The lenient To/Cc/Bcc reader (`AddressList`): what people type and paste, Outlook's lists among them.
struct AddressListTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let text: String
        let mailboxes: [String]     // "Name|address" or "|address"
        let invalid: [String]
        var testDescription: String { text.replacingOccurrences(of: "\n", with: "\\n") }
    }

    static let cases: [Case] = [
        Case(text: "", mailboxes: [], invalid: []),
        Case(text: "   ", mailboxes: [], invalid: []),
        Case(text: ",;,\n", mailboxes: [], invalid: []),
        Case(text: "ann@x.org", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "  ann@x.org  ", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "ann@x.org,", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "ann@x.org, ", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "ann@x.org,bob@y.org", mailboxes: ["|ann@x.org", "|bob@y.org"], invalid: []),
        Case(text: "ann@x.org; bob@y.org", mailboxes: ["|ann@x.org", "|bob@y.org"], invalid: []),
        Case(text: "ann@x.org\nbob@y.org\n", mailboxes: ["|ann@x.org", "|bob@y.org"], invalid: []),
        Case(text: "ann@x.org bob@y.org", mailboxes: ["|ann@x.org", "|bob@y.org"], invalid: []),
        Case(text: "Ann Other <ann@x.org>", mailboxes: ["Ann Other|ann@x.org"], invalid: []),
        // the Android outbox's case: the suggestion's insert sent as one entry
        Case(text: "Jeff Gardner <jeff20170316@gmail.com>, ", mailboxes: ["Jeff Gardner|jeff20170316@gmail.com"], invalid: []),
        Case(text: "<ann@x.org>", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "<ann@x.org>, <bob@y.org>", mailboxes: ["|ann@x.org", "|bob@y.org"], invalid: []),
        Case(text: "\"Other, Ann\" <ann@x.org>", mailboxes: ["Other, Ann|ann@x.org"], invalid: []),
        // Outlook: an unquoted comma in the name, semicolons between
        Case(text: "Gardner, Jeff <a@b.org>; Other, Ann <c@d.org>", mailboxes: ["Gardner, Jeff|a@b.org", "Other, Ann|c@d.org"], invalid: []),
        Case(text: "Gardner, Jeff <a@b.org>, Other, Ann <c@d.org>", mailboxes: ["Gardner, Jeff|a@b.org", "Other, Ann|c@d.org"], invalid: []),
        Case(text: "Gardner, Jeff <a@b.org>;", mailboxes: ["Gardner, Jeff|a@b.org"], invalid: []),
        // Gmail's copy
        Case(text: "\"Ann Other\" <ann@x.org>, \"Bob\" <bob@y.org>", mailboxes: ["Ann Other|ann@x.org", "Bob|bob@y.org"], invalid: []),
        // Apple Mail's copy
        Case(text: "Ann Other <ann@x.org>, bob@y.org, Carl <carl@z.org>", mailboxes: ["Ann Other|ann@x.org", "|bob@y.org", "Carl|carl@z.org"], invalid: []),
        Case(text: "\"a@b.org\" <real@x.org>", mailboxes: ["a@b.org|real@x.org"], invalid: []),
        Case(text: "\"Doe \\\"JD\\\" John\" <jd@x.org>", mailboxes: ["Doe \"JD\" John|jd@x.org"], invalid: []),
        Case(text: "ann@x.org (Ann Other)", mailboxes: ["Ann Other|ann@x.org"], invalid: []),
        Case(text: "ann@x.org (Ann Other), bob@y.org", mailboxes: ["Ann Other|ann@x.org", "|bob@y.org"], invalid: []),
        Case(text: "Ann (work) <ann@x.org>", mailboxes: ["Ann (work)|ann@x.org"], invalid: []),
        Case(text: "=?UTF-8?B?SW7DqHMgSmFjcXVldA==?= <ines@x.fr>", mailboxes: ["Inès Jacquet|ines@x.fr"], invalid: []),
        Case(text: "=?ISO-8859-1?Q?Andr=E9_Pirard?= <andre@x.be>", mailboxes: ["André Pirard|andre@x.be"], invalid: []),
        Case(text: "=?UTF-8?Q?J=C3=BCrgen?= =?UTF-8?Q?_M=C3=BCller?= <j@x.de>", mailboxes: ["Jürgen Müller|j@x.de"], invalid: []),
        Case(text: "mailto:ann@x.org", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "<mailto:ann@x.org>", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "mailto:ann@x.org?subject=Hi", mailboxes: ["|ann@x.org"], invalid: []),
        // dedupe, case aside: the first stays
        Case(text: "ann@x.org, ANN@X.ORG, Ann <ann@x.org>", mailboxes: ["|ann@x.org"], invalid: []),
        Case(text: "Bob <bob@y.org>, bob@y.org", mailboxes: ["Bob|bob@y.org"], invalid: []),
        // not addresses
        Case(text: "ann", mailboxes: [], invalid: ["ann"]),
        Case(text: "ann@", mailboxes: [], invalid: ["ann@"]),
        Case(text: "@x.org", mailboxes: [], invalid: ["@x.org"]),
        Case(text: "ann@localhost", mailboxes: [], invalid: ["ann@localhost"]),
        Case(text: "ann@x..org", mailboxes: [], invalid: ["ann@x..org"]),
        Case(text: "ann@x.org, bob", mailboxes: ["|ann@x.org"], invalid: ["bob"]),
        Case(text: "bob, ann@x.org", mailboxes: ["|ann@x.org"], invalid: ["bob"]),
        Case(text: "Ann <ann>", mailboxes: [], invalid: ["Ann <ann>"]),
        Case(text: "Ann Other <ann@x.org", mailboxes: ["|ann@x.org"], invalid: ["Ann Other <"]),
        Case(text: "<script>alert(1)</script>", mailboxes: [], invalid: ["<script>alert(1)</script>"]),
        Case(text: "ann@x.org\u{0}", mailboxes: [], invalid: ["ann@x.org\u{0}"]),
        Case(text: "\"unterminated <ann@x.org>", mailboxes: [], invalid: ["\"unterminated <ann@x.org>"]),
        Case(text: "a@b@c.org", mailboxes: [], invalid: ["a@b@c.org"]),
        Case(text: "Ann <ann@x.org> trailing", mailboxes: ["Ann|ann@x.org"], invalid: ["trailing"]),
        Case(text: "日本 <nihon@例え.jp>", mailboxes: ["日本|nihon@例え.jp"], invalid: []),
        Case(text: "o'brien@x.ie, first.last+tag@sub.x.co.uk", mailboxes: ["|o'brien@x.ie", "|first.last+tag@sub.x.co.uk"], invalid: []),
    ]

    @Test(arguments: cases) func reads(_ c: Case) {
        let p = AddressList.parse(c.text)
        #expect(p.mailboxes.map { ($0.name ?? "") + "|" + $0.address } == c.mailboxes, "\(c.text)")
        #expect(p.invalid == c.invalid, "\(c.text)")
    }

    @Test func aLongPasteIsQuick() {
        let text = (1...2000).map { "Person \($0), Some <p\($0)@x.org>" }.joined(separator: "; ")
        let start = Date()
        let p = AddressList.parse(text)
        #expect(p.mailboxes.count == 2000 && p.invalid.isEmpty)
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @Test func anOldOutboxEntryIsReadAgain() {
        let p = AddressList.normalize(["Jeff Gardner <jeff20170316@gmail.com>", "Gardner", "Jeff <a@b.org>", "c@d.org"])
        #expect(p.addresses == ["jeff20170316@gmail.com", "a@b.org", "c@d.org"])
        #expect(p.invalid.isEmpty)
    }

    @Test func theDisplayQuotesWhatNeedsIt() {
        #expect(NamedAddress(name: "Gardner, Jeff", address: "a@b.org").display == "\"Gardner, Jeff\" <a@b.org>")
        #expect(NamedAddress(name: "Ann", address: "a@b.org").display == "Ann <a@b.org>")
        #expect(NamedAddress(name: nil, address: "a@b.org").display == "a@b.org")
        // a display goes back through the reader unchanged
        let round = AddressList.parse([NamedAddress(name: "Doe, \"JD\"", address: "jd@x.org").display, "x@y.org"].joined(separator: ", "))
        #expect(round.mailboxes == [NamedAddress(name: "Doe, \"JD\"", address: "jd@x.org"), NamedAddress(name: nil, address: "x@y.org")])
    }

    @Test func theSuitesListsDecode() throws {
        let j = #"{"uid": 1, "to": "\"Gardner, Jeff\" <a@b.org>", "to_list": [{"name": "Gardner, Jeff", "address": "a@b.org"}], "cc_list": [], "from_parsed": {"name": "", "address": "c@d.org"}}"#
        let m = try JSONCoding.decoder.decode(MailMessage.self, from: Data(j.utf8))
        #expect(m.toList == [NamedAddress(name: "Gardner, Jeff", address: "a@b.org")])
        #expect(m.ccList == [])
        #expect(m.fromParsed == NamedAddress(name: nil, address: "c@d.org"))
        #expect(m.recipients(\.toList, \.to).map(\.title) == ["Gardner, Jeff"])
        let old = try JSONCoding.decoder.decode(MailMessage.self, from: Data(#"{"uid": 2, "to": "Gardner, Jeff <a@b.org>, x@y.org"}"#.utf8))
        #expect(old.recipients(\.toList, \.to).map(\.title) == ["Gardner, Jeff", "x@y.org"])
    }
}

/// An outbox item an older version queued with `Name <address>` as one entry, refused by the suite: read again, sent again.
@MainActor @Suite(.serialized) struct OutboxAddressRepairTests {
    @Test func aRefusedEntryIsReadAgainAndGoes() async throws {
        let cache = try Cache(inMemory: true)
        let m = try cache.enqueue(SendMailRequest(to: ["Jeff Gardner <jeff20170316@gmail.com>"], cc: ["Gardner", "Jeff <a@b.org>"], bcc: [], subject: "s", text: "t"))
        m.refused = true; m.lastError = "to: 'Jeff Gardner <jeff20170316@gmail.com>' is not an address"
        let other = try cache.enqueue(SendMailRequest(to: ["x@y.org"], cc: [], bcc: [], subject: "s", text: "t"))
        other.refused = true; other.lastError = "mailbox full"
        let broken = try cache.enqueue(SendMailRequest(to: ["nobody"], cc: [], bcc: [], subject: "s", text: "t"))
        broken.refused = true; broken.lastError = "to: 'nobody' is not an address"
        cache.save()
        #expect(cache.repairRefusedAddresses() == 1)
        #expect(m.to == ["jeff20170316@gmail.com"] && m.cc == ["a@b.org"] && !m.refused && m.lastError == nil)
        #expect(other.refused && broken.refused, "another refusal, or a list still wrong, stays for the person")
        // and whatever is queued goes as plain addresses
        #expect(OutboxMessage(to: ["Ann <a@x.org>, b@y.org"], cc: [], bcc: [], subject: "", text: "", inReplyTo: nil, draftUid: nil, attachments: []).request.to == ["a@x.org", "b@y.org"])
    }
}
