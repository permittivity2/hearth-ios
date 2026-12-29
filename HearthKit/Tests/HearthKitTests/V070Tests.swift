import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// A URLProtocol answering per host, so suites running side by side never share a handler.
final class HostStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handlers: [String: (URLRequest, Data) -> (Int, [String: String], Data)] = [:]
    nonisolated(unsafe) static var seen: [String: [(URLRequest, Data)]] = [:]
    static let lock = NSLock()

    static func api(_ host: String, _ h: @escaping (URLRequest, Data) -> (Int, [String: String], Data)) -> SuiteAPI {
        lock.withLock { handlers["api.\(host)"] = h; seen["api.\(host)"] = [] }
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [HostStub.self]
        return SuiteAPI(client: HearthClient(suite: try! Suite.of(host), tokens: StaticToken("t"), session: URLSession(configuration: c)))
    }
    static func requests(_ host: String) -> [(URLRequest, Data)] { lock.withLock { seen["api.\(host)"] ?? [] } }
    static func lastBody(_ host: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: requests(host).last?.1 ?? Data())) as? [String: Any] ?? [:]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open(); var buf = [UInt8](repeating: 0, count: 65536)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            s.close()
        }
        let host = request.url?.host ?? ""
        let h = Self.lock.withLock { () -> ((URLRequest, Data) -> (Int, [String: String], Data))? in
            Self.seen[host, default: []].append((request, body)); return Self.handlers[host]
        }
        let (status, headers, data) = h?(request, body) ?? (500, [:], Data())
        let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

func decode<T: Decodable>(_ t: T.Type, _ s: String) throws -> T { try JSONCoding.decoder.decode(T.self, from: Data(s.utf8)) }

// MARK: 1. reply-from

@Suite struct ReplyFromChosenTests {
    @Test func readCarriesReplyFrom() throws {
        let m = try decode(MailMessage.self, #"{"uid": 5, "to": "ann@example.com", "reply_from": "shop@ann.example.com", "delivered_to": "ann@example.com"}"#)
        #expect(m.replyFrom == "shop@ann.example.com")
        let none = try decode(MailMessage.self, #"{"uid": 6, "reply_from": null}"#)
        #expect(none.replyFrom == nil)
    }

    @Test func sendCarriesFromChosen() throws {
        let chosen = SendMailRequest(to: ["a@x.org"], subject: "s", text: "t", from: "shop@ann.example.com", fromChosen: true)
        let j = String(decoding: try JSONCoding.encoder.encode(chosen), as: UTF8.self)
        #expect(j.contains(#""from_chosen":true"#))
        let defaulted = SendMailRequest(to: ["a@x.org"], subject: "s", text: "t", from: "ann@example.com", fromChosen: false)
        #expect(String(decoding: try JSONCoding.encoder.encode(defaulted), as: UTF8.self).contains(#""from_chosen":false"#))
        let bare = SendMailRequest(to: ["a@x.org"], subject: "s", text: "t")
        #expect(!String(decoding: try JSONCoding.encoder.encode(bare), as: UTF8.self).contains("from_chosen"))
    }

    @Test func multipartCarriesFromChosen() async throws {
        let api = HostStub.api("rf.example") { _, _ in (202, [:], json(#"{"message_id": "<m@x>", "from_chosen": true}"#)) }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("rf-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: f)
        let r = try await api.mailSend(SendMailRequest(to: ["a@x.org"], subject: "s", text: "t", from: "me@x.org", fromChosen: true), files: [("a.txt", "text/plain", f)])
        #expect(r.fromChosen?.wrappedValue == true)
        let body = String(decoding: HostStub.requests("rf.example").last?.1 ?? Data(), as: UTF8.self)
        #expect(body.contains("name=\"from_chosen\"\r\n\r\ntrue"))
    }
}

// MARK: 2. tabs

@Suite struct TabOrderTests {
    let all = ["mail", "drive", "notes", "search", "calendar", "contacts", "chat", "settings"]

    @Test func standardOrder() {
        #expect(TabOrder.arrange(saved: nil, available: all) == ["search", "mail", "chat", "calendar", "drive", "contacts", "notes", "settings"])
    }
    @Test func savedOrderKeptAndMadeWhole() {
        // a saved order from before contacts were offered: contacts goes at the end, before Settings
        let saved = ["mail", "notes", "drive", "search", "calendar", "chat", "settings"]
        #expect(TabOrder.arrange(saved: saved, available: all) == ["mail", "notes", "drive", "search", "calendar", "chat", "contacts", "settings"])
    }
    @Test func unavailableLeftOutAndDuplicatesDropped() {
        #expect(TabOrder.arrange(saved: ["notes", "mail", "notes", "gone"], available: ["mail", "notes", "chat", "settings"]) == ["notes", "mail", "chat", "settings"])
    }
    @Test func perAccountAndMove() {
        let d = UserDefaults(suiteName: "taborder-\(UUID().uuidString)")!
        TabOrder.save(["mail", "search"], account: "a", defaults: d)
        #expect(TabOrder.load(account: "a", available: ["mail", "search"], defaults: d) == ["mail", "search"])
        #expect(TabOrder.load(account: "b", available: ["mail", "search"], defaults: d) == ["search", "mail"])
        #expect(TabOrder.move(["a", "b", "c"], "b", by: 1) == ["a", "c", "b"])
        #expect(TabOrder.move(["a", "b", "c"], "a", by: -1) == ["a", "b", "c"])
    }
}

// MARK: 3. settings

@Suite struct SettingsAPITests {
    @Test func blockedListAndBlocks() async throws {
        let api = HostStub.api("blocks.example") { req, _ in
            switch (req.httpMethod ?? "", req.url!.path) {
            case ("GET", "/api/v1/blocks"):
                #expect(req.url!.query == "q=deals")
                return (200, [:], json(#"{"items": [{"address": "deals@you.example.com", "kind": "domain", "blocked": true, "blocked_at": "2026-12-10T09:30:00Z", "blocked_via": "block_link", "why": "blocked 2026-12-10 09:30 from a message's link"}], "total": 1}"#))
            case ("POST", "/api/v1/blocks"): return (201, [:], json(#"{"address": "x@you.example.com", "blocked": true, "how": "added"}"#))
            case ("DELETE", "/api/v1/blocks/x@you.example.com"): return (200, [:], json(#"{"address": "x@you.example.com", "blocked": false}"#))
            default: return (404, [:], json(#"{"error": "no"}"#))
            }
        }
        let l = try await api.blockedList(q: "deals")
        #expect(l.items.first?.why == "blocked 2026-12-10 09:30 from a message's link")
        #expect(l.items.first?.blockedVia == "block_link")
        let r = try await api.blockAddress(" x@you.example.com ")
        #expect(r.how == "added" && r.blocked)
        #expect(HostStub.lastBody("blocks.example")["address"] as? String == "x@you.example.com")
        try await api.unblockAddress("x@you.example.com")
    }

    @Test func blockRefusalIsTheSuitesSentence() async throws {
        let api = HostStub.api("blocks2.example") { _, _ in (400, [:], json(#"{"error": "you@example.com is your own address: it cannot be blocked"}"#)) }
        do { _ = try await api.blockAddress("you@example.com"); Issue.record("no refusal") }
        catch let e as APIError { #expect(e.message == "you@example.com is your own address: it cannot be blocked") }
    }

    @Test func identitiesPagedAndChanged() async throws {
        let api = HostStub.api("ids.example") { req, body in
            switch (req.httpMethod ?? "", req.url!.path) {
            case ("GET", "/api/v1/mail/identities/list"):
                let q = req.url!.query ?? ""
                #expect(q.contains("limit=100"))
                let next = q.contains("offset=0") ? "100" : "null"
                return (200, [:], json(#"{"items": [{"id": 40, "email": "you@example.com", "name": "You", "organization": "", "reply_to": "", "bcc": "", "signature": "", "html_signature": false, "default": true, "made_by": "you", "changed": "2026-12-20T09:00:00Z"}], "total": 1604, "offset": 0, "limit": 100, "next": \#(next), "default": "you@example.com"}"#))
            case ("PATCH", "/api/v1/mail/identities/41"):
                let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
                #expect(b["reply_to"] as? String == "help@you.example.com")
                #expect(b["name"] == nil)
                return (200, [:], json(#"{"id": 41, "email": "shop@you.example.com", "reply_to": "help@you.example.com", "default": false}"#))
            case ("POST", "/api/v1/mail/identities"):
                return (400, [:], json(#"{"error": "'x@else.org' is not one of your addresses: you may send only from you@example.com"}"#))
            case ("DELETE", "/api/v1/mail/identities/40"):
                return (409, [:], json(#"{"error": "the default identity cannot be removed: make another one the default first"}"#))
            default: return (404, [:], json(#"{"error": "no"}"#))
            }
        }
        let p = try await api.identityList()
        #expect(p.items.first?.isDefault == true && p.items.first?.madeBy == "you" && p.total == 1604 && p.next == 100)
        let row = IdentityRow(id: 41, email: "shop@you.example.com", name: "You")
        let change = IdentityInput.changes(from: row, email: "shop@you.example.com", name: "You", organization: "", replyTo: "help@you.example.com", bcc: "", signature: "", isDefault: false)
        #expect(change == IdentityInput(replyTo: "help@you.example.com"))
        let u = try await api.identityUpdate(id: 41, change)
        #expect(u.replyTo == "help@you.example.com")
        await #expect(throws: APIError.self) { _ = try await api.identityCreate(IdentityInput(email: "x@else.org")) }
        do { try await api.identityDelete(id: 40) } catch let e as APIError { #expect(e.status == 409 && e.message.hasPrefix("the default identity")) }
    }

    @Test func aiConsentsAgreeAndWithdraw() async throws {
        let api = HostStub.api("ai.example") { req, body in
            switch (req.httpMethod ?? "", req.url!.path) {
            case ("GET", _): return (200, [:], json(#"{"items": [{"use": "search", "name": "Ask, in the search", "what": "w", "notice": "Ask sends your data ...", "sha": "abc", "agreed": false, "stale": false, "agreed_at": null, "available": true}, {"use": "contacts", "name": "Merge", "sha": "def", "agreed": true, "stale": true, "available": false}], "total": 2, "ai": true}"#))
            case ("POST", "/api/v1/ai/consents/search"):
                #expect(((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["sha"] as? String == "abc")
                return (200, [:], json(#"{"use": "search", "sha": "abc", "agreed": true, "stale": false, "available": true, "agreed_at": "2026-12-28T10:00:00Z"}"#))
            case ("DELETE", "/api/v1/ai/consents/search"): return (200, [:], json(#"{"use": "search", "agreed": false, "available": true}"#))
            default: return (404, [:], json(#"{"error": "no"}"#))
            }
        }
        let l = try await api.aiConsents()
        #expect(l.suiteHasAI && l["search"]?.inForce == false && l["contacts"]?.inForce == false && l["contacts"]?.stale == true)
        let a = try await api.aiConsentAgree(use: "search", sha: "abc")
        #expect(a.inForce)
        let w = try await api.aiConsentWithdraw(use: "search")
        #expect(!w.agreed)
    }
}

// MARK: 4. search

@Suite struct SearchAITests {
    @Test func hitsCarryHandlesOfEveryKind() throws {
        let a = try decode(SearchAnswer.self, #"{"q": "x", "sources": ["contacts", "calendar", "notes", "mail", "files"], "results": {"contacts": {"total": 1, "more": false, "hits": [{"kind": "contact", "id": "8d2e1f", "uid": "8d2e1f", "book_id": "contacts", "title": "Ann", "url": "https://contacts.example.com/c/8d2e1f"}]}, "calendar": {"hits": [{"kind": "event", "id": "7f3a9c", "uid": "7f3a9c", "calendar_id": "family", "file": "7f3a9c.ics", "title": "Dinner"}]}, "notes": {"hits": [{"kind": "note", "id": 12, "title": "Butter"}]}, "mail": {"hits": [{"kind": "mail", "uid": 351, "mailbox": "INBOX", "title": "Hi"}]}, "files": {"hits": [{"kind": "file", "id": 99, "title": "a.pdf"}]}}}"#)
        #expect(a.results?["contacts"]?.hits?.first?.target == .contact(uid: "8d2e1f"))
        #expect(a.results?["calendar"]?.hits?.first?.target == .event(calendar: "family", file: "7f3a9c.ics"))
        #expect(a.results?["notes"]?.hits?.first?.target == .note(id: 12))
        #expect(a.results?["mail"]?.hits?.first?.target == .mail(mailbox: "INBOX", uid: 351))
        #expect(a.results?["files"]?.hits?.first?.target == .file(id: 99))
    }

    @Test func askAnswerWithCitedSources() async throws {
        let api = HostStub.api("ask.example") { req, _ in
            #expect(req.url!.query?.contains("ai=1") == true)
            return (200, [:], json(#"{"q": "when is dinner", "results": {}, "answer": {"state": "answered", "answer": "Dinner is on Friday.", "cited": [{"kind": "event", "title": "Dinner", "calendar_id": "family", "file": "d.ics", "source": "calendar", "n": 1}], "queries": ["dinner"], "sources": ["calendar"]}}"#))
        }
        let a = try await api.search("when is dinner", ai: true)
        #expect(a.answer?.answer == "Dinner is on Friday.")
        #expect(a.answer?.cited?.first?.source == "calendar")
        #expect(a.answer?.cited?.first?.target == .event(calendar: "family", file: "d.ics"))
        #expect(SearchAIAnswer(state: "capped").stateWords != nil)
    }

    @Test func askBeforeTheAgreementIsTheNotice() async throws {
        let api = HostStub.api("ask2.example") { _, _ in (409, [:], json(#"{"error": "Ask needs your agreement to the search's AI notice first: ...", "consent_required": true, "use": "search", "sha": "abc"}"#)) }
        do { _ = try await api.search("x", ai: true); Issue.record("no refusal") }
        catch let e as APIError { #expect(e.status == 409 && e.details?["consent_required"] == .bool(true)) }
    }
}

// MARK: 5. calendar

@Suite struct CalendarGuestsTests {
    @Test func eventRowCarriesGuestsAlarmsAndKey() throws {
        let e = try decode(CalEvent.self, #"{"calendar": "family", "file": "a.ics", "start": "2027-01-10T10:00:00+01:00", "recurring": true, "occurrence_key": "20270110T100000", "is_organizer": true, "organizer": {"email": "me@x.org", "name": "Me"}, "attendees": [{"email": "ann@gmail.com", "name": null, "role": "optional", "rsvp_status": "accepted"}], "alarms": [{"minutes_before": 15, "action": "display"}, {"minutes_before": null, "action": "email", "trigger": "-PT0S", "related": "end"}]}"#)
        #expect(e.isOrganizer && e.attendees?.first?.isOptional == true && e.attendees?.first?.answerWords == "Going")
        #expect(e.occurrenceKey(suiteZone: nil) == "20270110T100000")
        #expect(e.alarms?.count == 2 && e.alarms?[1].minutesBefore == nil)
        #expect(CalAlarm.lead(15) == "15 minutes before" && CalAlarm.lead(1440) == "1 day before" && CalAlarm.lead(0) == "at the start")
    }

    @Test func inputSendsGuestsAlarmsAndMove() throws {
        var i = CalEventInput()
        i.attendees = [CalAttendee(email: "ann@gmail.com", role: "optional")]
        i.alarms = [CalAlarm(minutesBefore: 30, action: "email")]
        i.toCalendar = "work"
        let j = String(decoding: try JSONCoding.encoder.encode(i), as: UTF8.self)
        #expect(j.contains(#""attendees":[{"email":"ann@gmail.com","role":"optional"}]"#), "\(j)")
        #expect(j.contains(#""alarms":[{"action":"email","minutes_before":30}]"#), "\(j)")
        #expect(j.contains(#""to_calendar":"work""#))
    }

    @Test func displayAlarmsBecomeLocalNotifications() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var a = CalEvent(calendar: "c", file: "a.ics", title: "Dentist", start: CalTime.dateTime(now.addingTimeInterval(3600)), end: nil, location: "Main St")
        a.alarms = [CalAlarm(minutesBefore: 15), CalAlarm(minutesBefore: 30, action: "email"), CalAlarm(minutesBefore: 120)]
        var past = CalEvent(calendar: "c", file: "b.ics", title: "Past", start: CalTime.dateTime(now.addingTimeInterval(-60)), end: nil)
        past.alarms = [CalAlarm(minutesBefore: 5)]
        let f = AlarmPlan.fires([a, past, a], now: now)
        #expect(f.count == 1)   // the email one is the suite's; 120 before is already past; the past event none; doubles once
        #expect(f.first?.at == now.addingTimeInterval(3600 - 900))
        #expect(f.first?.body == "15 minutes before · Main St")
    }

    @Test func invitationsAnswerAndCalendars() async throws {
        let api = HostStub.api("inv.example") { req, body in
            switch (req.httpMethod ?? "", req.url!.path) {
            case ("GET", "/api/v1/calendar/invitations"):
                return (200, [:], json(#"{"items": [{"invitation_id": 7, "state": "new", "rsvp_status": "needs-action", "uid": "u", "organizer": {"email": "ann@example.com", "name": "Ann"}, "title": "Dinner", "start": "2026-01-24T19:00:00+01:00", "end": "2026-01-24T21:00:00+01:00", "all_day": false, "attendees": [], "calendar": null, "file": null}], "total": 1, "waiting": 1}"#))
            case ("POST", "/api/v1/calendar/invitations/7/answer"):
                return (200, [:], json(#"{"invitation_id": 7, "state": "accepted", "calendar": "family", "file": "f.ics", "organizer_told": true}"#))
            case ("PATCH", "/api/v1/calendar/calendars/family"):
                return (200, [:], json(##"{"slug": "family", "name": "Home", "color": "#ff0000"}"##))
            case ("DELETE", "/api/v1/calendar/calendars/old"):
                #expect(req.url!.query == "confirm=true")
                return (200, [:], json(#"{"deleted": "old"}"#))
            case ("POST", "/api/v1/calendar/events/family/f.ics/invite"):
                return (200, [:], json(#"{"calendar": "family", "file": "f.ics", "start": "2026-01-24", "invitations": {"sent": 2, "updated": 0, "cancelled": 0, "error": null}}"#))
            default: return (404, [:], json(#"{"error": "No calendar yet: make one first (POST /app/api/calendars)."}"#))
            }
        }
        let l = try await api.calendarInvitations()
        #expect(l.waiting == 1 && l.items.first?.organizer?.shown == "Ann" && l.items.first?.stateWords == "Waiting for your answer")
        let r = try await api.calendarInvitationAnswer(id: 7, answer: "accepted")
        #expect(r.state == "accepted" && r.organizerTold?.wrappedValue == true)
        let c = try await api.calendarChange(slug: "family", name: "Home", color: "#ff0000")
        #expect(c.name == "Home")
        try await api.calendarRemove(slug: "old")
        let again = try await api.calendarInviteResend(calendar: "family", file: "f.ics")
        #expect(again.invitations?.words == "Invitation mailed to 2 guests.")
        do { _ = try await api.calendarInvitationAnswer(id: 8, answer: "accepted") } catch let e as APIError { #expect(e.status == 404 && e.message.hasPrefix("No calendar yet")) }
    }
}

// MARK: 6. contacts

@Suite struct ContactsPhotoTrashTests {
    @Test func photoBytesSetAndRemove() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let api = HostStub.api("photo.example") { req, body in
            switch (req.httpMethod ?? "", req.url!.path) {
            case ("GET", "/api/v1/contacts/ann/photo"): return (200, ["Content-Type": "image/png"], png)
            case ("GET", "/api/v1/contacts/bob/photo"): return (404, [:], json(#"{"error": "no photo"}"#))
            case ("PUT", "/api/v1/contacts/ann/photo"):
                #expect(req.value(forHTTPHeaderField: "Content-Type") == "image/jpeg" && body == Data([1, 2]))
                return (200, [:], json(#"{"uid": "ann", "photo": {"mime": "image/jpeg", "bytes": 2}}"#))
            case ("DELETE", "/api/v1/contacts/ann/photo"): return (200, [:], json(#"{"uid": "ann"}"#))
            case ("POST", "/api/v1/contacts/trash/empty"):
                #expect(((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["confirm"] as? Bool == true)
                return (200, [:], json(#"{"ok": true, "deleted": 5, "failed": []}"#))
            case ("DELETE", "/api/v1/contacts/trash/old"):
                #expect(req.url!.query == "confirm=true")
                return (200, [:], json(#"{"ok": true}"#))
            default: return (404, [:], json(#"{"error": "no"}"#))
            }
        }
        let p = try await api.contactPhoto(uid: "ann")
        #expect(p?.data == png && p?.type == "image/png")
        #expect(try await api.contactPhoto(uid: "bob") == nil)
        try await api.contactSetPhoto(uid: "ann", data: Data([1, 2]), mimeType: "image/jpeg")
        try await api.contactRemovePhoto(uid: "ann")
        let e = try await api.contactsEmptyTrash()
        #expect(e.deletedCount == 5 && e.failedCount == 0)
        try await api.contactDestroy(uid: "old")
    }

    @MainActor @Test func phoneContactsStayOnTheDeviceApart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("local-\(UUID().uuidString)")
        let store = LocalContactsStore(account: "acct-1", folder: dir)
        try store.merge([LocalContact(id: "p1", name: "Zed", phones: ["+1 555 0101"]), LocalContact(id: "p2", name: "amy")])
        #expect(store.load().first { $0.id == "p1" }?.matches("0101") == true)
        try store.merge([LocalContact(id: "p1", name: "Zed Two")])
        let l = store.load()
        #expect(l.map(\.name) == ["amy", "Zed Two"])
        #expect(l[1].matches("two") && !l[1].matches("amy") && l[0].phones.isEmpty)
        // another account sees none of them, and the suite's queue of changes holds none
        #expect(LocalContactsStore(account: "acct-2", folder: dir).load().isEmpty)
        let cache = try Cache(inMemory: true).scoped("acct-1")
        #expect(ContactsQueue(cache: cache).ops.isEmpty)
        store.removeAll()
        #expect(store.load().isEmpty)
    }
}

// MARK: 7. footer links

@Suite struct FooterLinkTests {
    @Test func suiteLinksByTheAccountsOwnDomain() {
        let bd = "mailmasker.dev"
        #expect(FooterLink.classify(URL(string: "https://login.mailmasker.dev/block/AbC123")!, baseDomain: bd) == .block(token: "AbC123"))
        #expect(FooterLink.classify(URL(string: "https://calendar.mailmasker.dev/app/m/tok9")!, baseDomain: bd) == .calendar(token: "tok9"))
        #expect(FooterLink.classify(URL(string: "https://account.mailmasker.dev/")!, baseDomain: bd) == .suite(URL(string: "https://account.mailmasker.dev/")!))
        // another suite's block link is just a link: never hardcoded
        let other = URL(string: "https://login.mailmasker.org/block/AbC123")!
        #expect(FooterLink.classify(other, baseDomain: bd) == .external(other))
        #expect(FooterLink.classify(other, baseDomain: "mailmasker.org") == .block(token: "AbC123"))
        let lookalike = URL(string: "https://login.evilmailmasker.dev/block/x")!
        #expect(FooterLink.classify(lookalike, baseDomain: bd) == .external(lookalike))
        #expect(FooterLink.classify(URL(string: "mailto:ann@x.org?subject=hi")!, baseDomain: bd) == .mail("ann@x.org"))
    }

    @Test func blockableAddressesOfAMessage() throws {
        let ids = MailIdentities.fallback(email: "ann@example.com")
        let m = try decode(MailMessage.self, #"{"uid": 1, "to": "Shop <shop@ann.example.com>, ann@example.com, bob@else.org", "cc": "news@ann.example.com", "reply_from": "shop@ann.example.com"}"#)
        #expect(FooterLink.blockable(m, identities: ids, own: "ann@example.com") == ["shop@ann.example.com", "news@ann.example.com"])
    }

    @Test func textLinksFound() {
        let t = "Block: https://login.example.com/block/abc\nmail ann@x.org"
        let l = t.linkedRanges()
        #expect(l.count == 2 && l[0].url.absoluteString == "https://login.example.com/block/abc")
    }
}
