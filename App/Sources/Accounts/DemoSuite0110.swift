import Foundation
import HearthAPI
import HearthCache

/// `-HearthDemoSuite -HearthDemo0110`: 0.11.0's recipient suggestions on the made-up suite -- mail-recipients answers
/// from a small list (one of them the account's own masked address, which the app must never offer); with
/// `-HearthDemoSentCopy` (offline too) a copy of Sent and two contacts imported from the phone. Never used otherwise.
extension DemoSuiteProtocol {
    nonisolated(unsafe) static var v0110 = false

    nonisolated(unsafe) static let recipients0110: [[String: Any]] = [
        ["name": "Annie Remote", "address": "annie@remote.example", "source": "recent", "last_used": "2026-12-29T10:00:00Z", "uses": 2, "contact_id": NSNull()],
        ["name": "Ann Other", "address": "ann@example.net", "source": "contact", "last_used": NSNull(), "contact_id": "ann", "label": "home"],
        ["name": "Bob Builder", "address": "bob@example.net", "source": "contact", "last_used": NSNull(), "contact_id": "bob"],
        // the account's own masked address, as a suite might list it among the recent ones: never offered
        ["name": "Shop", "address": "Shop-7F3@annabelle.longname.example.net", "source": "recent", "last_used": "2026-12-29T11:00:00Z", "uses": 9],
    ]

    static func route0110(_ method: String, _ path: String, _ q: [String: String]) -> (Int, Any)? {
        guard v0110, method == "GET", path == "/api/v1/mail/recipients" else { return nil }
        let want = (q["q"] ?? "").lowercased()
        let items = recipients0110.filter { r in
            ((r["name"] as? String) ?? "").lowercased().contains(want) || ((r["address"] as? String) ?? "").lowercased().contains(want)
        }
        return (200, ["items": items, "total": items.count, "q": want])
    }

    static let abilities0110: [Ability] = [Ability(id: "mail-recipients", path: "/api/v1/mail/recipients", params: ["q", "limit"])]

    /// A copy of Sent (Ann three times, Sam once, a message to the account's own masked address) and two contacts
    /// imported from the phone (one with an address).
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
        _ = try? LocalContactsStore(account: account).merge([
            LocalContact(id: "demo-p1", name: "Pat Phoneonly", emails: ["pat@phone.example"], phones: ["+1 555 0199"]),
            LocalContact(id: "demo-p2", name: "Quinn Device", org: "Here Inc"),
        ])
    }
}
