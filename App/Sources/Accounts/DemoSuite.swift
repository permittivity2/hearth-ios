import Foundation
import HearthAPI
import HearthCache

/// `-HearthDemoSuite` (the UI tests, with `-HearthDemoAccounts -HearthDemoAddressBook`): a made-up suite for the first
/// demo account (example.net) answering the 0.7.0 abilities -- the reply-from of a message with footer links, the
/// blocked addresses, 1,604 identities, the AI approvals and Ask, invitations, guests and reminders, contact photos and
/// the trash -- so they are tested with no suite (CI). The invite box and mail-identities as `-HearthDemoInvites`
/// answers them; everything else fails as offline. Never used otherwise.
final class DemoSuiteProtocol: URLProtocol, @unchecked Sendable {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [DemoSuiteProtocol.self]
        return URLSession(configuration: c)
    }()
    static let lock = NSLock()
    nonisolated(unsafe) static var blocked: [(String, String)] = [("old-deals@annabelle.longname.example.net", "blocked 2026-12-10 09:30 from a message's link")]
    nonisolated(unsafe) static var identities: [Int64: [String: Any]] = {
        var d: [Int64: [String: Any]] = [1: ["id": 1, "email": "annabelle.longname@example.net", "name": "Annabelle", "default": true, "made_by": "you"]]
        for i in 2...1604 {
            d[Int64(i)] = ["id": i, "email": String(format: "alias%04d@example.net", i), "name": "Annabelle", "default": false, "made_by": "hearth"]
        }
        return d
    }()
    nonisolated(unsafe) static var agreed: Set<String> = []
    nonisolated(unsafe) static var hasCalendarMade = false
    nonisolated(unsafe) static var invitationState = "new"
    nonisolated(unsafe) static var photo: Data? = DemoSuiteProtocol.dot
    nonisolated(unsafe) static var trash = ["gone1": "Old Contact", "gone2": "Older Contact"]
    nonisolated(unsafe) static var lastEventBody: [String: Any] = [:]

    /// A 2x2 PNG (the photo every demo card has until removed).
    static let dot = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP4z8DAwMDAxMDAwMDAAAANHQEDK+mmyAAAAABJRU5ErkJggg==")

    static let notice = "Ask sends your question and what the search finds for it to an AI service, Anthropic, a third party."

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host, host == "api.example.net" else { return offline() }
        let method = request.httpMethod ?? "GET"
        let body = bodyData()
        let path = url.path
        let q = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        // `-HearthDemoChat`: the chat relay in memory with Bob and Cat (DemoChat.swift)
        if path.hasPrefix("/api/v1/chat/") && ProcessInfo.processInfo.arguments.contains("-HearthDemoChat") {
            let (s, d) = DemoChat.shared.app(method, String(path.dropFirst("/api/v1/chat".count)), query: q, body: body, device: request.value(forHTTPHeaderField: "X-Hearth-Device"))
            return reply(s, d, type: "application/json")
        }
        let answer: (Int, Any)? = Self.lock.withLock {
            if let r = Self.route0110(method, path, q, body) { return r }
            if let r = Self.route0100(method, path, q, body) { return r }
            if path.hasPrefix("/api/v1/invites") {
                let (s, b) = DemoInvitesProtocol.answer(host: host, method: method, body: body)
                return (s, Self.raw(b))
            }
            if (path == "/api/v1/mail/identities" && method == "GET") || path == "/api/v1/mail/send" {
                let (s, b) = DemoInvitesProtocol.mail(host: host, path: path, body: body)
                return (s, Self.raw(b))
            }
            return Self.route(method, path, q, body)
        }
        guard let (status, obj) = answer else { return offline() }
        if let b = obj as? Bytes {
            reply(status, b.data, type: b.type)
        } else if let data = obj as? Data {
            reply(status, data, type: "image/png")
        } else {
            let data = (obj as? RawJSON)?.data ?? ((try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8))
            reply(status, data, type: "application/json")
        }
    }

    struct RawJSON { let data: Data }
    static func raw(_ s: String) -> RawJSON { RawJSON(data: Data(s.utf8)) }

    private func offline() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }

    private func reply(_ status: Int, _ data: Data, type: String) {
        let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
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

    static func json(_ body: Data) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:] }
    static func err(_ status: Int, _ words: String) -> (Int, Any) { (status, ["error": words]) }

    nonisolated(unsafe) static let message: [String: Any] = [
        "uid": 100, "mailbox": "INBOX", "from": "Sender 1 <sender1@example.net>", "from_address": "sender1@example.net",
        "to": "\"Shop\" <Shop-7F3@annabelle.longname.example.net>, other@elsewhere.example",
        "reply_from": "deals@annabelle.longname.example.net",
        "subject": "Quarterly numbers", "date": "2026-12-27T09:00:00Z", "message_id": "<demo-100@example.net>",
        "text": "Hello.\n\n--\nReply from the alias: a reply to this message goes out from deals@annabelle.longname.example.net.\nBlock this address: https://login.example.net/block/demotoken\nAdd this to your calendar: https://calendar.example.net/app/m/demotok\nOur shop: https://www.example.com/shop",
    ]

    static func identityRows(_ q: String) -> [[String: Any]] {
        let all = identities.keys.sorted().compactMap { identities[$0] }
        let t = q.lowercased()
        return t.isEmpty ? all : all.filter { (($0["email"] as? String) ?? "").lowercased().contains(t) }
    }

    static func consent(_ use: String) -> [String: Any] {
        let names = ["search": "Ask, in the search", "calendar": "The calendar's AI", "calendar-auto": "Events proposed from mail", "contacts": "Merge & fix's AI"]
        return ["use": use, "name": names[use] ?? use, "what": "What \(names[use] ?? use) sends, in plain words.", "notice": use == "search" ? notice : "The notice of \(use).",
                "sha": "sha-\(use)", "agreed": agreed.contains(use), "stale": false, "agreed_at": agreed.contains(use) ? "2026-12-28T10:00:00Z" : NSNull(),
                "available": use != "calendar-auto"]
    }

    static func route(_ method: String, _ path: String, _ q: [String: String], _ body: Data) -> (Int, Any)? {
        if let r = route090(method, path, q, body) { return r }
        if let r = route080(method, path, q, body) { return r }
        let parts = path.split(separator: "/").map(String.init)   // api v1 ...
        switch (method, path) {
        case ("GET", "/api/v1/mail/messages/100"): return (200, message)
        case ("GET", "/api/v1/blocks"):
            return (200, ["items": blocked.map { ["address": $0.0, "kind": "domain", "blocked": true, "why": $0.1] }, "total": blocked.count])
        case ("POST", "/api/v1/blocks"):
            let a = (json(body)["address"] as? String ?? "").lowercased()
            if a == "annabelle.longname@example.net" { return err(400, "annabelle.longname@example.net is your own address: it cannot be blocked") }
            guard a.hasSuffix("@annabelle.longname.example.net") || a.hasSuffix("@example.net") else { return err(404, "\(a) is not an address of yours") }
            if blocked.contains(where: { $0.0 == a }) { return (200, ["address": a, "blocked": true, "how": "already"]) }
            blocked.insert((a, "blocked 2026-12-29 01:00 through the API"), at: 0)
            return (201, ["address": a, "blocked": true, "how": "added"])
        case ("GET", "/api/v1/mail/identities/list"):
            let rows = identityRows(q["q"] ?? "")
            let off = Int(q["offset"] ?? "0") ?? 0, lim = Int(q["limit"] ?? "100") ?? 100
            let page = Array(rows.dropFirst(off).prefix(lim))
            let next: Any = off + lim < rows.count ? off + lim : NSNull()
            return (200, ["items": page, "total": rows.count, "offset": off, "limit": lim, "next": next, "default": "annabelle.longname@example.net"])
        case ("POST", "/api/v1/mail/identities"):
            let b = json(body); let e = (b["email"] as? String ?? "").lowercased()
            guard e.hasSuffix("@example.net") || e.hasSuffix("@annabelle.longname.example.net") else {
                return err(400, "'\(e)' is not one of your addresses: you may send only from annabelle.longname@example.net, any address at annabelle.longname.example.net or 40 aliases")
            }
            let id = (identities.keys.max() ?? 0) + 1
            identities[id] = ["id": id, "email": e, "name": b["name"] ?? "", "default": false, "made_by": "you"]
            return (201, identities[id]!)
        case ("GET", "/api/v1/ai/consents"):
            return (200, ["items": ["search", "calendar", "calendar-auto", "contacts"].map(consent), "total": 4, "ai": true])
        case ("GET", "/api/v1/search"):
            if q["ai"] == "1" {
                guard agreed.contains("search") else { return (409, ["error": "Ask needs your agreement to the search's AI notice first: \(notice)", "consent_required": true, "use": "search", "sha": "sha-search"]) }
                return (200, ["q": q["q"] ?? "", "sources": ["calendar"], "results": ["calendar": ["total": 1, "more": false, "hits": [["kind": "event", "title": "Dentist", "calendar_id": "personal", "file": "dentist.ics", "id": "dentist", "uid": "dentist"]]]],
                              "answer": ["state": "answered", "answer": "Your dentist appointment is today at 14:00.", "cited": [["kind": "event", "title": "Dentist", "calendar_id": "personal", "file": "dentist.ics", "source": "calendar", "n": 1]], "queries": ["dentist"], "sources": ["calendar"]]])
            }
            return (200, ["q": q["q"] ?? "", "sources": ["contacts"], "results": ["contacts": ["total": 1, "more": false, "hits": [["kind": "contact", "title": "Ann Other", "id": "ann", "uid": "ann", "book_id": "contacts"]]]]])
        case ("GET", "/api/v1/calendar/invitations"):
            let inv: [String: Any] = ["invitation_id": 7, "state": invitationState, "rsvp_status": invitationState == "new" ? "needs-action" : invitationState, "uid": "inv7",
                                      "organizer": ["email": "bob@example.net", "name": "Bob Builder"], "title": "Board dinner", "location": "Main St 3",
                                      "start": CalTime.dateTime(Date().addingTimeInterval(3 * 86400)), "end": CalTime.dateTime(Date().addingTimeInterval(3 * 86400 + 7200)),
                                      "all_day": false, "recurring": false, "attendees": [], "calendar": NSNull(), "file": NSNull()]
            return (200, ["items": [inv], "total": 1, "waiting": invitationState == "new" ? 1 : 0])
        case ("POST", "/api/v1/calendar/invitations/7/answer"):
            guard hasCalendarMade else { return err(404, "No calendar yet: make one first.") }
            invitationState = json(body)["answer"] as? String ?? "accepted"
            return (200, ["invitation_id": 7, "state": invitationState, "calendar": "calendar", "file": "inv7.ics", "organizer_told": true])
        case ("POST", "/api/v1/calendar/calendars"):
            hasCalendarMade = true
            return (201, ["slug": "calendar", "name": json(body)["name"] ?? "Calendar"])
        case ("GET", "/api/v1/calendar/calendars"):
            var items: [[String: Any]] = [["slug": "personal", "name": "Personal", "color": "#2F6DB5"], ["slug": "work", "name": "Work", "color": "#2E8B57"]]
            if hasCalendarMade { items.append(["slug": "calendar", "name": "Calendar"]) }
            return (200, ["items": items, "total": items.count, "timezone": TimeZone.current.identifier])
        case ("POST", "/api/v1/calendar/events"):
            let b = json(body); lastEventBody = b
            let guests = (b["attendees"] as? [[String: Any]]) ?? []
            var e = b; e["calendar"] = b["calendar"] ?? "personal"; e["file"] = "new.ics"; e["is_organizer"] = true
            e["attendees"] = guests.map { var g = $0; g["rsvp_status"] = "needs-action"; return g }
            e["invitations"] = ["sent": guests.count, "updated": 0, "cancelled": 0]
            return (201, e)
        case ("POST", _) where path.hasSuffix("/invite"):
            return (200, ["ok": true, "invitations": ["sent": ["friend@gmail.com"], "updated": [], "cancelled": []]])
        case ("GET", "/api/v1/contacts/trash"):
            return (200, ["items": trash.sorted { $0.key < $1.key }.map { ["uid": $0.key, "name": $0.value, "book": "trash", "trashed": "2026-12-20T10:00:00Z"] }, "total": trash.count, "days": 30])
        case ("POST", "/api/v1/contacts/trash/empty"):
            let n = trash.count; trash = [:]
            return (200, ["ok": true, "deleted": n, "failed": []])
        default: break
        }
        if method == "DELETE", parts.count == 4, parts[2] == "blocks" {
            let a = parts[3].lowercased()
            guard let i = blocked.firstIndex(where: { $0.0 == a }) else { return err(404, "\(a) is not blocked") }
            blocked.remove(at: i)
            return (200, ["address": a, "blocked": false])
        }
        if parts.count == 5, parts[2] == "mail", parts[3] == "identities", let id = Int64(parts[4]) {
            guard var row = identities[id] else { return err(404, "no identity of yours with that id") }
            if method == "PATCH" {
                for (k, v) in json(body) where k != "default" { row[k] = v }
                identities[id] = row
                return (200, row)
            }
            if method == "DELETE" {
                if row["default"] as? Bool == true { return err(409, "the default identity cannot be removed: make another one the default first") }
                identities[id] = nil
                return (200, ["id": id, "removed": true])
            }
            return (200, row)
        }
        if parts.count == 5, parts[2] == "calendar", parts[3] == "calendars" {
            if method == "PATCH" { var b = json(body); b["slug"] = parts[4]; return (200, b) }
            if method == "DELETE" { return (200, ["deleted": parts[4]]) }
        }
        if parts.count == 5, parts[2] == "ai", parts[3] == "consents" {
            let use = parts[4]
            if method == "POST" {
                guard json(body)["sha"] as? String == "sha-\(use)" else { return err(400, "that is not the notice's sha: read it again") }
                agreed.insert(use)
            } else { agreed.remove(use) }
            return (200, consent(use))
        }
        if parts.count == 5, parts[2] == "contacts", parts[4] == "photo" {
            switch method {
            case "GET": if let p = photo { return (200, p) } else { return err(404, "no photo") }
            case "PUT": photo = body; return (200, ["uid": parts[3], "photo": ["mime": "image/jpeg", "bytes": body.count]])
            default: photo = nil; return (200, ["uid": parts[3]])
            }
        }
        if method == "DELETE", parts.count == 5, parts[2] == "contacts", parts[3] == "trash" {
            trash[parts[4]] = nil
            return (200, ["ok": true])
        }
        if method == "GET", parts.count == 4, parts[2] == "contacts", parts[3] == "ann" {
            return (200, ["uid": "ann", "name": "Ann Other", "has_photo": photo != nil, "emails": [["value": "ann@example.net", "type": "home", "pref": true]], "starred": true, "etag": "\"demo\""])
        }
        return nil
    }

    /// The abilities the demo suite lists on top of the address book's (`DemoAddressBook`).
    static let abilities: [Ability] = ["mail-identities", "blocked-list", "block-address", "unblock-address", "mail-identity-list", "mail-identity",
                                       "mail-identity-create", "mail-identity-update", "mail-identity-delete", "ai-consents", "ai-consent-agree",
                                       "ai-consent-withdraw", "calendar-invitations", "calendar-invitation-answer", "calendar-invite-resend",
                                       "calendar-change", "calendar-remove", "calendar-create", "contacts-photo", "contacts-set-photo",
                                       "contacts-remove-photo", "contacts-empty-trash", "contacts-destroy"].map { Ability(id: $0, path: "/api/v1/demo") }
        + [Ability(id: "calendar-add", method: "POST", path: "/api/v1/calendar/events", params: ["attendees", "alarms"])]
}
