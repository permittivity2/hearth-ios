import Foundation
import HearthAPI
import HearthCache

/// `-HearthDemoSuite -HearthDemo0110`: the recipient suggestions and the phone import on the made-up suite --
/// mail-recipients answers from a small list (one of them the account's own masked address, which the app must never
/// offer) plus every card imported through contacts-import, which keeps the cards (a UID there already is left
/// alone) and contacts-update changes them. `-HearthDemoSentCopy` (offline too): a copy of Sent.
/// `-HearthDemoLeftOnPhone`: two cards of the retired "On this phone only" list. Never used otherwise.
extension DemoSuiteProtocol {
    nonisolated(unsafe) static var v0110 = false
    /// Cards imported into the made-up address book: UID -> (name, address).
    nonisolated(unsafe) static var imported: [String: (name: String, address: String?)] = [:]
    nonisolated(unsafe) static var importOrder: [String] = []

    nonisolated(unsafe) static let recipients0110: [[String: Any]] = [
        ["name": "Annie Remote", "address": "annie@remote.example", "source": "recent", "last_used": "2026-12-29T10:00:00Z", "uses": 2, "contact_id": NSNull(), "favorite": false],
        ["name": "Ann Other", "address": "ann@example.net", "source": "contact", "last_used": NSNull(), "contact_id": "ann", "label": "home", "favorite": true],
        ["name": "Bob Builder", "address": "bob@example.net", "source": "contact", "last_used": NSNull(), "contact_id": "bob", "favorite": false],
        // the account's own masked address, as a suite might list it among the recent ones: never offered
        ["name": "Shop", "address": "Shop-7F3@annabelle.longname.example.net", "source": "recent", "last_used": "2026-12-29T11:00:00Z", "uses": 9],
    ]

    /// The vCards of an import: UID, FN, the first EMAIL.
    static func cards(_ text: String) -> [(uid: String, name: String, address: String?)] {
        text.components(separatedBy: "BEGIN:VCARD").dropFirst().map { block in
            var uid = "", name = "", address: String?
            for line in block.components(separatedBy: "\r\n") {
                if line.hasPrefix("UID:") { uid = String(line.dropFirst(4)) }
                else if line.hasPrefix("FN:") { name = String(line.dropFirst(3)) }
                else if line.hasPrefix("EMAIL"), address == nil, let c = line.firstIndex(of: ":") { address = String(line[line.index(after: c)...]) }
            }
            return (uid, name, address)
        }
    }

    static func route0110(_ method: String, _ path: String, _ q: [String: String], _ body: Data) -> (Int, Any)? {
        guard v0110 else { return nil }
        switch (method, path) {
        case ("GET", "/api/v1/mail/recipients"):
            let want = (q["q"] ?? "").lowercased()
            let fromImport: [[String: Any]] = importOrder.compactMap { u in
                guard let c = imported[u], let a = c.address else { return nil }
                return ["name": c.name, "address": a, "source": "contact", "last_used": NSNull(), "contact_id": u, "favorite": false]
            }
            let items = (recipients0110 + fromImport).filter { r in
                ((r["name"] as? String) ?? "").lowercased().contains(want) || ((r["address"] as? String) ?? "").lowercased().contains(want)
            }
            return (200, ["items": items, "total": items.count, "q": want, "unavailable": [String: Any]()])
        case ("POST", "/api/v1/contacts/import"):
            let text = json(body)["text"] as? String ?? ""
            var added = 0, existed = 0
            for c in cards(text) {
                if imported[c.uid] != nil { existed += 1; continue }
                imported[c.uid] = (c.name, c.address); importOrder.append(c.uid); added += 1
            }
            return (200, ["ok": true, "cards": added + existed, "added": added, "existed": existed, "failed": 0, "book": ["slug": "contacts", "name": "Contacts"]])
        case ("POST", "/api/v1/mail/send") where json(body)["to"] != nil:
            // the suite's own check: every entry one plain address
            let b = json(body)
            for k in ["to", "cc", "bcc"] {
                for a in (b[k] as? [String]) ?? [] where !AddressList.looksLikeAddress(a) { return err(400, "\(k): '\(a)' is not an address") }
            }
            return (202, ["message_id": "<demo-0120@example.net>", "from": "annabelle.longname@example.net", "queued": "queued as DEMO",
                          "to": b["to"] ?? [], "cc": b["cc"] ?? []])
        case ("PATCH", _) where path.hasPrefix("/api/v1/contacts/ios-"):
            let uid = String(path.dropFirst("/api/v1/contacts/".count))
            guard imported[uid] != nil else { return err(404, "no such contact") }
            let b = json(body)
            let name = [b["given"] as? String ?? "", b["family"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
            let first = ((b["emails"] as? [[String: Any]])?.first?["value"] as? String)
            imported[uid] = (name, first)
            return (200, ["uid": uid, "name": name])
        default:
            return nil
        }
    }

    static let abilities0110: [Ability] = [Ability(id: "mail-recipients", path: "/api/v1/mail/recipients", params: ["q", "limit", "kinds"]),
                                           Ability(id: "contacts-import", method: "POST", path: "/api/v1/contacts/import", params: ["text", "book", "name"])]

    /// A copy of Sent: Ann three times, Sam once, a message to the account's own masked address.
    @MainActor static func seed0110(cache c: Cache, account: String) {
        func h(_ uid: Int64, _ to: String, _ date: String, cc: String? = nil) -> MailHeader {
            var m = MailHeader(uid: uid, from: "Annabelle <annabelle.longname@example.net>", to: to, subject: "Sent \(uid)", date: date, flags: MailFlags(seen: true))
            m.cc = cc
            return m
        }
        c.put(Cache.mailKey("Sent"), MailPage(mailbox: "Sent", items: [
            h(40, "Ann Other <ann@example.net>", "2026-12-28T09:00:00Z"),
            h(39, "\"Sam Sent\" <sam@sent.example>", "2026-12-20T09:00:00Z", cc: "Ann Other <ann@example.net>"),
            h(38, "\"Shop\" <shop-7f3@annabelle.longname.example.net>", "2026-12-19T09:00:00Z"),
            h(37, "ann@example.net", "2026-12-10T09:00:00Z"),
        ]))
    }

    /// Two cards of the retired "On this phone only" list (one with an address).
    @MainActor static func seedLeftOnPhone(account: String) {
        _ = try? LocalContactsStore(account: account).merge([
            LocalContact(id: "demo-p1", name: "Pat Phoneonly", emails: ["pat@phone.example"], phones: ["+1 555 0199"]),
            LocalContact(id: "demo-p2", name: "Quinn Device", org: "Here Inc"),
        ])
    }
}
