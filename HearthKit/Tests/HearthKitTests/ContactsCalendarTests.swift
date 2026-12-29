import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// The address book and the calendar (0.6.0): the answers as the suite gives them, the edit's changed fields, the
/// queue of changes made offline, the times and the day's columns.
@Suite struct ContactsModelTests {
    func decode<T: Decodable>(_ s: String, as: T.Type) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(s.utf8))
    }

    static let card = #"""
    {"uid": "7f3a", "name": "Ann Other", "email": "ann@example.com", "tel": "+1 555 0100",
     "emails": [{"value": "ann@example.com", "type": "home", "pref": true}, {"value": "ann@work.example", "type": "work", "pref": false}],
     "tels": [{"value": "+1 555 0100", "type": "cell", "pref": true, "label": "iPhone"}],
     "org": "Example Co", "title": "Engineer", "nickname": "", "starred": true, "labels": ["Friends", "Starred"], "birthday": "1980-04-02",
     "has_photo": false, "book": "contacts", "updated": "20261228T100000Z", "etag": "\"e1\"",
     "n": {"family": "Other", "given": "Ann", "additional": "", "prefix": "", "suffix": ""}, "org_units": [],
     "urls": [{"value": "https://ann.example", "type": "home"}],
     "addresses": [{"type": "home", "pobox": "", "ext": "", "street": "1 Main St", "city": "Springfield", "region": "IL", "code": "62701", "country": "USA", "text": ""}],
     "note": "Met at the fair", "photo": null, "trashed": null, "version": "3.0"}
    """#

    @Test func decodesACardAndAPage() throws {
        let c = try decode(Self.card, as: Contact.self)
        #expect(c.uid == "7f3a" && c.displayName == "Ann Other" && c.starred && c.etag == "\"e1\"")
        #expect(c.allEmails.count == 2 && c.allTels.first?.label == "iPhone" && c.allTels.first?.pref == true)
        #expect(c.addresses?.first?.lines == ["1 Main St", "Springfield IL 62701", "USA"])
        #expect(c.n?.family == "Other" && c.sortKey.hasPrefix("other"))
        #expect(c.indexLetter == "A")
        let b = try #require(c.birthdayParts)
        #expect(b.year == 1980 && b.month == 4 && b.day == 2)
        let page = try decode(#"{"items": [{"uid": "a", "name": "Émile", "starred": 0}, {"uid": "b", "name": "", "org": "", "email": "x@y.z"}], "total": 2, "offset": 0, "limit": 100, "next": null}"#, as: ContactPage.self)
        #expect(page.items.count == 2 && page.next == nil)
        #expect(page.items[0].indexLetter == "E" && !page.items[0].starred)
        #expect(page.items[1].displayName == "x@y.z")
        #expect(Contact(uid: "z", name: "42 Club").indexLetter == "#")
        #expect(try decode(#"{"uid": "c", "birthday": "--12-25"}"#, as: Contact.self).birthdayParts.map { [$0.year ?? 0, $0.month, $0.day] } == [0, 12, 25])
    }

    @Test func searchFindsByWordsAndDigits() throws {
        let c = try decode(Self.card, as: Contact.self)
        #expect(c.matches("ann"))
        #expect(c.matches("EXAMPLE co"))
        #expect(c.matches("friends"))
        #expect(c.matches("fair"))
        #expect(c.matches("5550100"))
        #expect(!c.matches("bob"))
        #expect(Contact(uid: "e", name: "Émile Zola").matches("emile"))
    }

    @Test func anEditSendsOnlyWhatChanged() throws {
        let c = try decode(Self.card, as: Contact.self)
        var f = ContactForm(contact: c)
        #expect(f.given == "Ann" && f.family == "Other" && f.tels.first?.type == "cell")
        #expect(ContactInput.changes(from: c, to: f).isEmpty)
        f.org = "New Co"
        f.tels.append(ContactValue(value: " +1 555 0199 ", type: "work"))
        let i = ContactInput.changes(from: c, to: f)
        #expect(i.org == "New Co" && i.tels?.map(\.value) == ["+1 555 0100", "+1 555 0199"])
        #expect(i.given == nil && i.emails == nil && i.addresses == nil && i.labels == nil && i.starred == nil)
        // the PATCH body: snake_case keys, nothing unchanged
        let body = try JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(i.withEtag("\"e1\""))) as! [String: Any]
        #expect(Set(body.keys) == ["org", "tels", "etag"])
        // a new card sends every field typed
        var n = ContactForm(); n.given = "Bob"; n.emails = [ContactValue(value: "bob@example.org", type: "work")]
        let made = ContactInput.changes(from: nil, to: n)
        #expect(made.given == "Bob" && made.emails?.first?.value == "bob@example.org")
        #expect(ContactForm(contact: Contact(uid: "q", name: "Cher")).given == "Cher")
    }

    @Test func theIndexListsThem() {
        let idx = AbilityIndex(abilities: ["contacts-list", "contacts-get", "calendars", "calendar-events"].map { Ability(id: $0, path: "/api/v1/x") })
        #expect(idx.hasContacts && idx.hasCalendar && !idx.canEditContacts && !idx.canEditCalendar)
        #expect(!AbilityIndex.empty.hasContacts && !AbilityIndex.empty.hasCalendar)
    }

    @Test func searchHitsOpenInTheApp() {
        var h = SearchHit(); h.kind = "contact"; h.url = "https://contacts.example.org/c/7f3a%20b"
        #expect(h.target == .contact(uid: "7f3a b"))
        var e = SearchHit(); e.kind = "event"; e.url = "https://calendar.example.org/ann%40example.org/family/abc123.ics"
        #expect(e.target == .event(calendar: "family", file: "abc123.ics"))
        var w = SearchHit(); w.kind = "contact"; w.url = "https://calendar.example.org/ann%40example.org/contacts/abc.vcf"
        #expect(w.target == .web(URL(string: "https://calendar.example.org/ann%40example.org/contacts/abc.vcf")!))
    }
}

@MainActor
@Suite(.serialized) struct ContactsQueueTests {
    func card(_ uid: String, _ name: String, starred: Bool = false) -> Contact { Contact(uid: uid, name: name, starred: starred) }

    @Test func foldsChangesToOneCard() throws {
        let q = ContactsQueue(cache: try Cache(inMemory: true).scoped("a"))
        var i = ContactInput(); i.given = "Ann"
        let made = q.enqueue(ContactOp(kind: .create, uid: "local-1", input: i))
        var j = ContactInput(); j.org = "Co"
        q.enqueue(ContactOp(kind: .update, uid: "local-1", input: j))
        q.enqueue(ContactOp(kind: .star, uid: "local-1"))
        #expect(q.ops.count == 1 && q.ops[0].id == made.id)
        #expect(q.ops[0].input?.given == "Ann" && q.ops[0].input?.org == "Co" && q.ops[0].input?.starred == true)
        // a card never made and deleted: nothing to send
        q.enqueue(ContactOp(kind: .delete, uid: "local-1"))
        #expect(q.ops.isEmpty)
        // a star and its undo cancel out
        q.enqueue(ContactOp(kind: .star, uid: "u"))
        q.enqueue(ContactOp(kind: .unstar, uid: "u"))
        #expect(q.ops.isEmpty)
    }

    @Test func overlayShowsWhatWaits() {
        var i = ContactInput(); i.given = "Zed"; i.family = "New"
        var j = ContactInput(); j.org = "Moved Co"
        let ops = [ContactOp(kind: .create, uid: "local-9", input: i), ContactOp(kind: .update, uid: "a", input: j),
                   ContactOp(kind: .delete, uid: "b"), ContactOp(kind: .star, uid: "c"), ContactOp(kind: .restore, uid: "t")]
        let out = ContactsQueue.overlay(ops, on: [card("a", "Ann"), card("b", "Bob"), card("c", "Cat")], trash: [card("t", "Tom")])
        #expect(out.map(\.uid) == ["a", "c", "local-9", "t"])
        #expect(out[0].org == "Moved Co" && out[1].starred && out[2].displayName == "Zed New")
    }

    @Test func senderNamesNewCardsAndStopsOffline() async throws {
        let q = ContactsQueue(cache: try Cache(inMemory: true).scoped("a"))
        var i = ContactInput(); i.given = "Ann"
        q.enqueue(ContactOp(kind: .create, uid: "local-1", input: i))
        q.enqueue(ContactOp(kind: .star, uid: "x"))
        var online = false
        var calls: [String] = []
        let sender = ContactsSender(queue: q, calls: .init(
            create: { input in
                if !online { throw APIError(status: 0, message: "no connection") }
                calls.append("create \(input.given ?? "")"); return Contact(uid: "s-1", name: input.given)
            },
            update: { uid, _ in calls.append("update \(uid)"); return Contact(uid: uid) },
            delete: { uid in calls.append("delete \(uid)") },
            restore: { uid in calls.append("restore \(uid)"); return Contact(uid: uid) },
            star: { uid, on in calls.append("star \(uid) \(on)") }))
        let r1 = await sender.flush()
        #expect(r1.offline && r1.sent == 0 && q.ops.count == 2 && q.ops[0].lastError == "no connection" && !q.ops[0].refused)
        // an edit made while it waited goes to the card the suite makes
        var j = ContactInput(); j.org = "Co"
        q.enqueue(ContactOp(kind: .update, uid: "local-1", input: j))
        #expect(q.ops.count == 2)
        online = true
        let r2 = await sender.flush()
        #expect(r2.sent == 2 && r2.renamed == ["local-1": "s-1"] && q.ops.isEmpty)
        #expect(calls == ["create Ann", "star x true"])
        #expect(q.cache.get(ContactsQueue.cardKey("s-1"), as: Contact.self)?.value.uid == "s-1")
    }

    @Test func aRefusalStaysAndTheRestGoes() async throws {
        let q = ContactsQueue(cache: try Cache(inMemory: true).scoped("a"))
        var i = ContactInput(); i.org = "X"; i.etag = "\"old\""
        q.enqueue(ContactOp(kind: .update, uid: "a", input: i))
        q.enqueue(ContactOp(kind: .delete, uid: "b"))
        q.enqueue(ContactOp(kind: .delete, uid: "gone"))
        var deleted: [String] = []
        let sender = ContactsSender(queue: q, calls: .init(
            create: { _ in Contact(uid: "n") },
            update: { _, _ in throw APIError(status: 409, message: "This contact was changed somewhere else after you read it; read it again before changing it.") },
            delete: { uid in if uid == "gone" { throw APIError(status: 404, message: "No such contact.") }; deleted.append(uid) },
            restore: { uid in Contact(uid: uid) },
            star: { _, _ in }))
        let r = await sender.flush()
        #expect(r.refused == 1 && r.sent == 2 && deleted == ["b"])
        #expect(q.ops.count == 1 && q.ops[0].refused && q.ops[0].lastError?.hasPrefix("This contact was changed") == true)
        // Send again drops the stale etag (the person chose to overwrite)
        q.retry(q.ops[0].id)
        #expect(!q.ops[0].refused && q.ops[0].input?.etag == nil)
        q.discard(q.ops[0].id)
        #expect(q.ops.isEmpty && q.cache.get(ContactsQueue.key, as: [ContactOp].self) == nil)
    }

    @Test func keptPerAccount() throws {
        let root = try Cache(inMemory: true)
        ContactsQueue(cache: root.scoped("a")).enqueue(ContactOp(kind: .star, uid: "x"))
        #expect(ContactsQueue(cache: root.scoped("a")).ops.count == 1)
        #expect(ContactsQueue(cache: root.scoped("b")).ops.isEmpty)
    }
}

@Suite struct CalendarModelTests {
    func decode<T: Decodable>(_ s: String, as: T.Type) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(s.utf8))
    }

    @Test func readsRowsAndTimes() throws {
        let list = try decode(#"""
        {"items": [
          {"calendar": "family", "calendar_name": "Family", "color": "#2F6DB5", "file": "a1.ics", "uid": "a1", "etag": "\"x\"", "title": "Dentist",
           "location": "Main St", "description": "", "start": "2026-01-20T16:00:00+01:00", "end": "2026-01-20T17:00:00+01:00", "all_day": false,
           "recurring": false, "recurrence_id": null, "changed": false},
          {"calendar": "family", "file": "b2.ics", "title": "Trip", "start": "2026-01-15", "end": "2026-01-17", "all_day": true, "recurring": true,
           "recurrence_id": "20260115", "changed": true}],
         "total": 2, "from": "2026-01-01", "to": "2026-01-31", "timezone": "Europe/Berlin", "errors": []}
        """#, as: CalEventList.self)
        #expect(list.items.count == 2 && list.timezone == "Europe/Berlin")
        let d = list.items[0]
        #expect(d.startDate == Date(timeIntervalSince1970: 1_768_921_200))   // 15:00Z
        #expect(d.endDate!.timeIntervalSince(d.startDate!) == 3600 && d.id == "family/a1.ics#")
        let t = list.items[1]
        #expect(t.allDay && t.changed && t.id == "family/b2.ics#20260115")
        // a whole day is that day here, the end exclusive: the 15th and 16th, not the 17th
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let day = { (n: Int) in cal.date(from: DateComponents(year: 2026, month: 1, day: n))! }
        #expect(t.touches(day: day(15), calendar: cal) && t.touches(day: day(16), calendar: cal) && !t.touches(day: day(17), calendar: cal) && !t.touches(day: day(14), calendar: cal))
    }

    @Test func timesGoOutWithTheirOffset() {
        let d = Date(timeIntervalSince1970: 1_768_921_200)
        #expect(CalTime.dateTime(d, zone: TimeZone(identifier: "America/Chicago")!) == "2026-01-20T09:00:00-06:00")
        #expect(CalTime.dateTime(d, zone: TimeZone(identifier: "UTC")!) == "2026-01-20T15:00:00Z")
        #expect(CalTime.parse("2026-01-20T09:00:00-06:00") == d)
        #expect(CalTime.parse("2026-01-20T15:00:00Z") == d)
        #expect(CalTime.parse("2026-01-20T16:00", zone: TimeZone(identifier: "Europe/Berlin")) == d)
    }

    @Test func theFirstOccurrenceIsNamedByItsStart() {
        var e = CalEvent(calendar: "c", file: "f.ics", title: "Standup", start: "2026-01-20T10:00:00+01:00", end: nil, recurring: true)
        #expect(e.occurrenceKey(suiteZone: TimeZone(identifier: "Europe/Berlin")) == "20260120T100000")
        e.recurrenceId = "20260127T100000"
        #expect(e.occurrenceKey(suiteZone: nil) == "20260127T100000")
        let single = CalEvent(calendar: "c", file: "g.ics", title: "x", start: "2026-01-20T10:00:00+01:00", end: nil)
        #expect(single.occurrenceKey(suiteZone: nil) == nil)
        #expect(single.endDate!.timeIntervalSince(single.startDate!) == 3600)
    }

    @Test func overlappingEventsSitSideBySide() {
        let t0 = Date(timeIntervalSince1970: 0)
        let h = { (x: Double) in t0.addingTimeInterval(x * 3600) }
        let slots = DayLayout.columns([(h(9), h(10)), (h(9.5), h(11)), (h(10), h(10.5)), (h(12), h(13))])
        #expect(slots[0] == .init(column: 0, of: 2))
        #expect(slots[1] == .init(column: 1, of: 2))
        #expect(slots[2] == .init(column: 0, of: 2))   // 9-10 ended: its column is free again
        #expect(slots[3] == .init(column: 0, of: 1))
    }
}

extension NetworkTests {
    @Test func contactsCalls() async throws {
        StubProtocol.reset { req, body in
            let path = req.url!.path
            switch (req.httpMethod ?? "GET", path) {
            case ("GET", "/api/v1/contacts"):
                let off = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "offset" }!.value!
                return off == "0" ? (200, [:], json(#"{"items": [{"uid": "a", "name": "Ann"}], "total": 2, "offset": 0, "limit": 1, "next": 1}"#))
                                  : (200, [:], json(#"{"items": [{"uid": "b", "name": "Bob"}], "total": 2, "offset": 1, "limit": 1, "next": null}"#))
            case ("POST", "/api/v1/contacts"):
                let sent = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]
                #expect(sent?["given"] as? String == "Cat")
                return (201, [:], json(#"{"uid": "c9", "name": "Cat"}"#))
            case ("PATCH", "/api/v1/contacts/a b"):
                return (409, [:], json(#"{"error": "This contact was changed somewhere else after you read it; read it again before changing it.", "current": {"uid": "a b"}}"#))
            case ("DELETE", "/api/v1/contacts/a"):
                return (200, [:], json(#"{"ok": true, "uid": "a", "trashed": true, "days": 30}"#))
            case ("POST", "/api/v1/contacts/a/restore"):
                return (200, [:], json(#"{"uid": "a", "name": "Ann"}"#))
            case ("POST", "/api/v1/contacts/a/star"), ("DELETE", "/api/v1/contacts/a/star"):
                return (200, [:], json(#"{"uid": "a", "starred": \#(req.httpMethod == "POST"), "etag": "\"2\""}"#))
            case ("GET", "/api/v1/contacts/labels"):
                return (200, [:], json(#"{"items": [{"name": "Friends", "count": 3}], "total": 1}"#))
            case ("GET", "/api/v1/contacts/trash"):
                return (200, [:], json(#"{"items": [{"uid": "t", "name": "Tom", "trashed": "2026-12-28T10:00:00Z"}], "total": 1, "days": 30}"#))
            default:
                return (404, [:], json(#"{"error": "no such ability"}"#))
            }
        }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        #expect(try await api.contactsAll(pageSize: 1).map(\.uid) == ["a", "b"])
        var i = ContactInput(); i.given = "Cat"
        #expect(try await api.contactCreate(i).uid == "c9")
        await #expect(throws: APIError.self) { try await api.contactUpdate(uid: "a b", ContactInput()) }
        #expect(StubProtocol.requests.last?.url?.absoluteString.hasSuffix("/api/v1/contacts/a%20b") == true)
        _ = try? await api.contact(uid: "q?x#y%")
        #expect(StubProtocol.requests.last?.url?.absoluteString.hasSuffix("/api/v1/contacts/q%3Fx%23y%25") == true, "\(StubProtocol.requests.last?.url?.absoluteString ?? "")")
        try await api.contactDelete(uid: "a")
        #expect(try await api.contactRestore(uid: "a").name == "Ann")
        #expect(try await api.contactStar(uid: "a", on: true).starred)
        #expect(try await api.contactStar(uid: "a", on: false).starred == false)
        #expect(try await api.contactLabels().first?.name == "Friends")
        let trash = try await api.contactsTrash()
        #expect(trash.days == 30 && trash.items.first?.trashed != nil)
    }

    @Test func calendarCalls() async throws {
        StubProtocol.reset { req, body in
            let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            switch (req.httpMethod ?? "GET", req.url!.path) {
            case ("GET", "/api/v1/calendar/calendars"):
                return (200, [:], json(##"{"items": [{"slug": "family", "name": "Family", "color": "#2F6DB5"}], "total": 1, "timezone": "Europe/Berlin"}"##))
            case ("GET", "/api/v1/calendar/events"):
                #expect(q["from"] == "2026-01-01" && q["to"] == "2026-01-31")
                return (200, [:], json(#"{"items": [], "total": 0, "from": "2026-01-01", "to": "2026-01-31", "timezone": "Europe/Berlin", "errors": []}"#))
            case ("POST", "/api/v1/calendar/events"):
                let sent = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]
                #expect(sent?["all_day"] as? Bool == true && sent?["repeat"] as? String == "weekly" && sent?["start"] as? String == "2026-01-15")
                return (201, [:], json(#"{"calendar": "family", "file": "n.ics", "title": "Swim", "start": "2026-01-15", "end": "2026-01-16", "all_day": true, "recurring": true, "repeat": "weekly"}"#))
            case ("PATCH", "/api/v1/calendar/events/family/n.ics"):
                #expect(q["recurrence_id"] == "20260122")
                let sent = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]
                #expect(Set(sent?.keys.map { $0 } ?? []) == ["title", "etag"])
                return (200, [:], json(#"{"calendar": "family", "file": "n.ics", "title": "Swim (late)", "start": "2026-01-22", "end": "2026-01-23", "all_day": true, "recurrence_id": "20260122", "changed": true}"#))
            case ("DELETE", "/api/v1/calendar/events/family/n.ics"):
                return q["recurrence_id"] != nil ? (200, [:], json(#"{"ok": true, "deleted": "occurrence", "recurrence_id": "20260129"}"#))
                                                  : (409, [:], json(#"{"error": "This event was changed somewhere else after you read it; read it again before deleting it."}"#))
            default:
                return (404, [:], json(#"{"error": "No such calendar."}"#))
            }
        }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        let cals = try await api.calendars()
        #expect(cals.items.first?.title == "Family" && cals.timezone == "Europe/Berlin")
        #expect(try await api.calendarEvents(from: "2026-01-01", to: "2026-01-31").items.isEmpty)
        var add = CalEventInput(); add.title = "Swim"; add.start = "2026-01-15"; add.end = "2026-01-16"; add.allDay = true; add.repeat = "weekly"
        let made = try await api.calendarAdd(add)
        #expect(made.repeat == "weekly" && made.allDay)
        var patch = CalEventInput(); patch.title = "Swim (late)"; patch.etag = "\"e\""
        let one = try await api.calendarUpdate(calendar: "family", file: "n.ics", recurrenceId: "20260122", patch)
        #expect(one.changed && one.recurrenceId == "20260122")
        try await api.calendarDelete(calendar: "family", file: "n.ics", recurrenceId: "20260129")
        do {
            try await api.calendarDelete(calendar: "family", file: "n.ics", etag: "\"old\"")
            Issue.record("a stale delete went through")
        } catch let e as APIError {
            #expect(e.isConflict && e.message.hasPrefix("This event was changed"))
        }
        #expect(StubProtocol.requests.last?.url?.query?.contains("etag=") == true)
    }
}
