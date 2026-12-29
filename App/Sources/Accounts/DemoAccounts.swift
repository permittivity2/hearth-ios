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
            // the newest message opened once, so a reply can be shown offline: it came to a masked address of the
            // account's own domain (the reply-from test)
            let local = (record.email ?? "x@x").split(separator: "@").first.map(String.init) ?? "x"
            let msg = #"{"uid": 100, "mailbox": "INBOX", "from": "Sender 1 <sender1@\#(record.baseDomain)>", "from_address": "sender1@\#(record.baseDomain)", "to": "\"Shop\" <Shop-7F3@\#(local).\#(record.baseDomain)>, other@elsewhere.example", "subject": "\#(subjects[0])", "date": "2026-12-27T09:00:00Z", "message_id": "<demo-100@\#(record.baseDomain)>", "text": "Hello."}"#
            let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
            if let m = try? d.decode(MailMessage.self, from: Data(msg.utf8)) { c.put(Cache.messageKey("INBOX", 100), m) }
            c.put(Cache.cursorKey, "demo")
        }
        if UserDefaults.standard.string(forKey: AppModel.activeKey) == nil { UserDefaults.standard.set(first.id, forKey: AppModel.activeKey) }
    }
}

/// `-HearthDemoInvites` (the UI tests, with `-HearthDemoAccounts`): a made-up suite's invite box. example.net's
/// account may invite (2 left: each send takes one; `taken@example.com` is refused as invited already);
/// example.org's is frozen ("Invites open in 12 days"). Also example.net's addresses (`mail-identities`: its own,
/// its own domain, 40 aliases, a catch-all) and `mail-send`, which refuses a From outside them in the suite's
/// sentence. Every other call fails as offline. Never used otherwise.
final class DemoInvitesProtocol: URLProtocol, @unchecked Sendable {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [DemoInvitesProtocol.self]
        return URLSession(configuration: c)
    }()
    nonisolated(unsafe) static var left: [String: Int] = ["api.example.net": 2]
    nonisolated(unsafe) static var sent: [String: [String]] = [:]
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              url.path.hasPrefix("/api/v1/invites") || url.path == "/api/v1/mail/identities" || url.path == "/api/v1/mail/send" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let (status, body) = url.path.hasPrefix("/api/v1/mail/") ? Self.mail(host: host, path: url.path, body: bodyData())
            : Self.lock.withLock { Self.answer(host: host, method: request.httpMethod ?? "GET", body: bodyData()) }
        let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func bodyData() -> Data {
        if let b = request.httpBody { return b }
        guard let s = request.httpBodyStream else { return Data() }
        s.open(); defer { s.close() }
        var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
        while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
        return d
    }

    static func identities(host: String) -> String {
        let bd = host.hasPrefix("api.") ? String(host.dropFirst(4)) : host
        // the demo accounts' addresses (DemoAccounts.first/second)
        let me = bd == "example.net" ? "annabelle.longname@example.net" : "bob@example.org"
        let local = me.split(separator: "@").first.map(String.init) ?? "x"
        var items = [#"{"address": "\#(me)", "kind": "own", "name": "Demo", "default": true, "note": "your address", "identity": "\#(me)"}"#,
                     #"{"address": "*@\#(local).\#(bd)", "kind": "own-domain-pattern", "name": "Demo", "default": false, "note": "any address at \#(local).\#(bd): every one reaches your mailbox (your masked addresses)", "identity": null}"#]
        items += (0..<40).map { #"{"address": "alias\#(String(format: "%02d", $0))@\#(bd)", "kind": "alias", "name": "Demo", "default": false, "note": "an alias of yours", "identity": "alias\#(String(format: "%02d", $0))@\#(bd)"}"# }
        items.append(#"{"address": "*@catchall.example", "kind": "catch-all-domain", "name": "Demo", "default": false, "note": "any address at catchall.example: its catch-all is yours", "identity": "\#(local)@catchall.example"}"#)
        return #"{"default": "\#(me)", "own_domain": "*@\#(local).\#(bd)", "total": \#(items.count), "items": [\#(items.joined(separator: ","))], "rule": "you may send from \#(me), any address at \#(local).\#(bd), 40 aliases or any address at catchall.example"}"#
    }

    private static func mail(host: String, path: String, body: Data) -> (Int, String) {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        let ids = try? d.decode(MailIdentities.self, from: Data(identities(host: host).utf8))
        if path == "/api/v1/mail/identities" { return (200, identities(host: host)) }
        let from = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["from"] as? String ?? ids?.default ?? ""
        guard let ids, ReplyFrom.matches(from, ids) else {
            return (400, #"{"error": "'\#(from)' is not one of your addresses: you may send only from \#(ids?.rule?.replacingOccurrences(of: "you may send from ", with: "") ?? "your own") (mail-identities lists them)"}"#)
        }
        return (202, #"{"message_id": "<demo@\#(host)>", "from": "\#(from)", "queued": "queued as DEMO"}"#)
    }

    private static func answer(host: String, method: String, body: Data) -> (Int, String) {
        let frozen = left[host] == nil
        let n = left[host] ?? 5
        switch method {
        case "GET":
            if frozen {
                return (200, #"{"open": false, "left": 5, "quota": 5, "used": 0, "opens_in_days": 12, "reason": "Invites open in 12 days.", "items": [], "total": 0}"#)
            }
            let open = n > 0
            let reason = open ? "null" : #""You have no invites left.""#
            return (200, #"{"open": \#(open), "left": \#(n), "quota": 5, "used": \#(5 - n), "opens_in_days": null, "reason": \#(reason), "items": [], "total": 0}"#)
        case "POST":
            if frozen { return (403, #"{"error": "Invites open in 12 days."}"#) }
            if n <= 0 { return (403, #"{"error": "You have no invites left."}"#) }
            let address = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["address"] as? String ?? ""
            if address.lowercased() == "taken@example.com" || sent[host, default: []].contains(address.lowercased()) {
                return (409, #"{"error": "Someone has invited \#(address) (or an address like it) already."}"#)
            }
            guard InviteBox.looksLikeAddress(address) else { return (400, #"{"error": "\#(address) is not an email address."}"#) }
            left[host] = n - 1
            sent[host, default: []].append(address.lowercased())
            return (201, #"{"invite_id": \#(10 + sent[host]!.count), "address": "\#(address)", "mailed": true, "left": \#(n - 1), "expires_at": "2027-01-10T10:00:00Z"}"#)
        default:
            return (404, #"{"error": "no invite of yours with that id is out"}"#)
        }
    }
}

