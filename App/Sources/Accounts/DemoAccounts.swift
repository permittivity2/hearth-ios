import Foundation
import HearthAPI
import HearthAuth
import HearthCache

/// `-HearthDemoAccounts` (the UI tests and the screenshots, with `-HearthSimulateOffline`): two attached accounts of
/// two made-up suites, each with a copy of its inbox and an unread count, so the account menu, the switch and the red
/// number can be shown with no suite at all. Never used otherwise.
@MainActor
enum DemoAccounts {
    static let first = AccountRecord(id: "demo-1", baseDomain: "example.net", email: "annabelle.longname@example.net")
    static let second = AccountRecord(id: "demo-2", baseDomain: "example.org", email: "bob@example.org")

    static func seed(store: SessionStore, cache root: Cache) {
        let meta = OAuthMetadata(issuer: "demo", authorizationEndpoint: "https://login.invalid/a", tokenEndpoint: "https://login.invalid/t")
        for (record, unread, subjects) in [(first, 3, ["Quarterly numbers", "Lunch on Friday?", "Your order has shipped", "Minutes of the meeting"]),
                                           (second, 5, ["Welcome to the suite", "Photos from the trip", "Re: the garden", "Invoice 1042", "Reminder", "Weekend plans"])] {
            try? store.upsert(record)
            try? store.save(StoredSession(baseDomain: record.baseDomain, email: record.email, clientId: "demo", oauth: meta,
                                          tokens: TokenSet(accessToken: "demo", refreshToken: nil, expiresAt: 4_000_000_000, scope: nil)), for: record.id)
            let c = root.scoped(record.id)
            c.put(Cache.mailboxesKey, [Mailbox(name: "INBOX", role: "inbox", messages: Int64(subjects.count), unseen: Int64(unread)),
                                       Mailbox(name: "Sent", role: "sent"), Mailbox(name: "Archive", role: "archive"), Mailbox(name: "Trash", role: "trash")])
            let items = subjects.enumerated().map { i, s in
                MailHeader(uid: Int64(100 - i), from: "Sender \(i + 1) <sender\(i + 1)@\(record.baseDomain)>", subject: s,
                           date: "2026-12-2\(7 - min(i, 6))T09:00:00Z", flags: MailFlags(seen: i >= unread, flagged: false))
            }
            c.put(Cache.mailKey("INBOX"), MailPage(mailbox: "INBOX", items: items))
            c.put(Cache.cursorKey, "demo")
        }
        if UserDefaults.standard.string(forKey: AppModel.activeKey) == nil { UserDefaults.standard.set(first.id, forKey: AppModel.activeKey) }
    }
}
