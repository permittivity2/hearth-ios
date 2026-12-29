import Testing
import Foundation
@testable import HearthAPI

/// 0.8.0: drive copy and move, the space, the unread filter, mail-read's HTML and inline parts, suggestions by
/// Message-ID, numbered names, a message as a note or a calendar entry.
struct V080Tests {
    static func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    static let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    /// Tuesday 29 December 2026, 10:00 UTC.
    static let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 10))!

    func found(_ s: String) -> DateGuess.Found? { DateGuess.find(s, now: Self.now, calendar: Self.utc) }
    func day(_ y: Int, _ m: Int, _ d: Int) -> DateGuess.Day { DateGuess.Day(year: y, month: m, day: d) }
    func t(_ h: Int, _ m: Int = 0) -> DateGuess.Time { DateGuess.Time(hour: h, minute: m) }

    // MARK: copy and move

    @Test func copyAsksByIdsAndReadsTheCopies() async throws {
        let api = HostStub.api("copy.example") { req, _ in
            #expect(req.url?.path == "/api/v1/drive/copy")
            return (200, ["Content-Type": "application/json"], Self.json(["ok": true, "ids": [88], "source_ids": [57], "failed": [], "notice": "1 item copied to Albums.", "to_id": 12,
                                                                          "items": [["id": 88, "parent_id": 12, "name": "a (2).jpg", "is_dir": false, "renamed": true, "source_id": 57]]]))
        }
        let r = try await api.driveCopy(ids: [57], toId: 12)
        let body = HostStub.lastBody("copy.example")
        #expect(body["ids"] as? [Int] == [57])
        #expect(body["to_id"] as? Int == 12)
        #expect(body["to"] == nil)
        #expect(r.items?.first?.wasRenamed == true)
        #expect(r.items?.first?.sourceId == 57)
        #expect(r.words == "1 item copied to Albums.")
    }

    @Test func copyToTheTopSaysAnEmptyFolder() async throws {
        let api = HostStub.api("copytop.example") { _, _ in (200, [:], Self.json(["ok": true, "ids": [3], "items": []])) }
        _ = try await api.driveCopy(ids: [1, 2], toId: nil)
        let body = HostStub.lastBody("copytop.example")
        #expect(body["to"] as? String == "")
        #expect(body["to_id"] == nil)
    }

    @Test func copyOverTheQuotaIsTheSuitesSentence() async throws {
        let api = HostStub.api("quota.example") { _, _ in (507, [:], Self.json(["error": "the copy (2.3 MB) would take you over your quota of 1 GB: 1.2 MB left"])) }
        do { _ = try await api.driveCopy(ids: [1], toId: 2); Issue.record("no error") }
        catch let e as APIError { #expect(e.status == 507); #expect(e.message.contains("over your quota")) }
    }

    @Test func moveSaysRenameOnlyWhenAsked() async throws {
        let api = HostStub.api("move.example") { _, _ in
            (200, [:], Self.json(["ok": false, "ids": [], "failed": [["rel": "a.jpg", "name": "a.jpg", "why": "there is already something called a.jpg there", "status": 409]], "notice": "Nothing moved."]))
        }
        let r = try await api.driveMove(ids: [57], toId: 12)
        #expect(HostStub.lastBody("move.example")["on_conflict"] == nil)
        #expect(r.onlyNameClashes)
        #expect(r.words.contains("a.jpg: there is already something called a.jpg there"))
        _ = try await api.driveMove(ids: [57], toId: 12, rename: true)
        #expect(HostStub.lastBody("move.example")["on_conflict"] as? String == "rename")
        #expect(!DriveCopyMoveResult.isNameClash("It is there already."))
        #expect(DriveCopyMoveResult.isNameClash("There is already something called a.jpg there."))
    }

    @Test func aFolderOfTheTopIsFoundOrMade() async throws {
        nonisolated(unsafe) var made = false
        let api = HostStub.api("folder.example") { req, _ in
            if req.url?.path == "/api/v1/drive/mkdir" { made = true; return (201, [:], Self.json(["ok": true, "id": 61, "notice": "Folder created."])) }
            return (200, [:], Self.json(["items": [["id": 5, "name": "email attachments.txt", "is_dir": false]]]))
        }
        #expect(try await api.driveFolder(named: "Email Attachments") == 61)
        #expect(made)
        let api2 = HostStub.api("folder2.example") { _, _ in (200, [:], Self.json(["items": [["id": 7, "name": "Email attachments", "is_dir": true]]])) }
        #expect(try await api2.driveFolder(named: "Email Attachments") == 7)
    }

    // MARK: names

    @Test func namesAreNumberedAsTheDriveDoes() {
        #expect(FileNames.numbered("a.pdf", 2) == "a (2).pdf")
        #expect(FileNames.numbered("notes", 3) == "notes (3)")
        #expect(FileNames.numbered(".bashrc", 2) == ".bashrc (2)")
        #expect(FileNames.numbered("archive.tar.gz", 2) == "archive.tar (2).gz")
        #expect(FileNames.free("a.pdf", taken: []) == "a.pdf")
        #expect(FileNames.free("a.pdf", taken: ["A.PDF", "a (2).pdf"]) == "a (3).pdf")
        #expect(FileNames.freeAll(["a.pdf", "a.pdf", "b.txt"], taken: ["a.pdf"]) == ["a (2).pdf", "a (3).pdf", "b.txt"])
    }

    // MARK: space

    @Test func theSpaceInPlainWords() throws {
        let data = Data(#"{"email":"a@b.c","space":{"mail":{"used_bytes":2362232012,"used_mb":2253,"limit_mb":102400,"unlimited":false,"own_limit":false,"percent":2.2,"over":false,"messages":4210,"counted_at":"2026-12-28T10:40:00Z"},"drive":{"used_bytes":1288490188,"used_mb":1229,"limit_mb":0,"unlimited":true,"own_limit":true,"percent":null,"over":false,"files":312,"counted_at":null},"counted_at":"2026-12-28T10:40:00Z"}}"#.utf8)
        let a = try JSONCoding.decoder.decode(Account.self, from: data)
        let mail = try #require(a.space?.mail), drive = try #require(a.space?.drive)
        #expect(mail.messages == 4210)
        #expect(SpaceWords.limitWords(mail) == "The suite's default limit")
        #expect(SpaceWords.line(mail).contains("of 100 GB used (2.2 %)"))
        #expect(abs((mail.fraction ?? 0) - 0.022) < 0.0001)
        #expect(drive.isUnlimited)
        #expect(drive.fraction == nil)
        #expect(SpaceWords.limitWords(drive) == "No limit")
        #expect(SpaceWords.line(drive).hasSuffix("used. No limit."))
        #expect(SpaceWords.line(SpaceUse(usedBytes: nil, limitMb: 100)) == "Not counted yet")
        #expect(SpaceWords.limitWords(SpaceUse(usedBytes: 1, limitMb: 5, ownLimit: true)) == "Your own limit")
        #expect(SpaceWords.line(SpaceUse(usedBytes: 6 * 1024 * 1024, limitMb: 5, percent: 120, over: true)).contains("over the limit"))
        #expect(SpaceWords.percent(42.4) == "42 %")
        // an older suite: no space
        #expect(try JSONCoding.decoder.decode(Account.self, from: Data(#"{"email":"a@b.c"}"#.utf8)).space == nil)
    }

    // MARK: unread filter

    @Test func theUnreadOnesFromTheSuite() async throws {
        let api = HostStub.api("unseen.example") { req, _ in
            #expect(URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "unseen", value: "1")) == true)
            return (200, [:], Self.json(["mailbox": "INBOX", "items": [["uid": 9, "subject": "new", "flags": ["seen": false]]], "total": 1, "next": NSNull()]))
        }
        let p = try await api.mailList(mailbox: "INBOX", unseen: true)
        #expect(p.items.map(\.uid) == [9])
        var i = AbilityIndex(abilities: [Ability(id: "mail-list", path: "/api/v1/mail/messages", params: ["mailbox", "q"])])
        #expect(!i.mailListUnseen)
        i.abilities = [Ability(id: "mail-list", path: "/api/v1/mail/messages", params: ["mailbox", "q", "unseen"])]
        #expect(i.mailListUnseen)
    }

    // MARK: html

    @Test func mailReadCarriesHtmlAndInlineParts() throws {
        let data = Data(#"{"uid":5,"subject":"Hi","text":"Hi","html":"<p>Hi <img src=\"cid:logo@x\"></p>","html_truncated":false,"attachments":[{"index":1,"name":"logo.png","type":"image/png","size":10,"content_id":"logo@x","inline":true},{"index":2,"name":"a.pdf","type":"application/pdf","size":99,"content_id":null,"inline":false}]}"#.utf8)
        let m = try JSONCoding.decoder.decode(MailMessage.self, from: data)
        #expect(m.html?.contains("cid:logo@x") == true)
        #expect(m.htmlTruncated?.wrappedValue == false)
        #expect(m.attachments?.first?.isInline == true)
        #expect(m.fileAttachments.map(\.index) == [2])
        #expect(HTMLMail.attachment(for: "<LOGO@x>", in: m.attachments ?? [])?.index == 1)
        // 0.9.0: the suite's rule alone (inline + content_id); a part the suite does not call inline is a file even
        // when its Content-ID appears in the HTML (hearthd 0.124.0 calls such a part inline itself)
        var related = m
        related.attachments?[0].inline = LooseBool(wrappedValue: false)
        #expect(related.fileAttachments.map(\.index) == [1, 2])
        // inline without a Content-ID: nothing the HTML can name, a file
        var noCid = m
        noCid.attachments?[0].contentId = nil
        #expect(noCid.fileAttachments.map(\.index) == [1, 2])
        // an older suite: no html, every attachment a file
        let old = try JSONCoding.decoder.decode(MailMessage.self, from: Data(#"{"uid":5,"attachments":[{"index":1,"name":"a"}]}"#.utf8))
        #expect(old.html == nil)
        #expect(old.fileAttachments.count == 1)
    }

    @Test func htmlIsCleanedForTheSandbox() {
        let raw = """
        <html><head><meta http-equiv="refresh" content="0;url=https://evil.example"><script>alert(1)</script></head>
        <body onload="x()"><a href="javascript:steal()">x</a><a href="https://shop.example/x">shop</a>
        <img src="https://track.example/p.gif" width="1" height="1"><img src="https://img.example/a.jpg" width="600">
        <img src="cid:logo@x" alt="logo"><iframe src="https://e.example"></iframe><form action="https://f.example"><input></form>
        <div style="background:url('https://bg.example/b.png')">t</div></body></html>
        """
        let s = HTMLMail.sanitized(raw)
        #expect(!s.contains("<script"))
        #expect(!s.lowercased().contains("onload"))
        #expect(!s.contains("javascript:"))
        #expect(!s.contains("http-equiv=\"refresh\""))
        #expect(!s.contains("track.example"))
        #expect(s.contains("img.example/a.jpg"))
        #expect(s.contains("hearth-cid:logo@x"))
        #expect(!s.contains("<iframe"))
        #expect(!s.contains("<form"))
        #expect(s.contains("https://shop.example/x"))
        #expect(HTMLMail.hasRemoteContent(raw))
        #expect(!HTMLMail.hasRemoteContent("<p>plain <img src=\"cid:a\"></p>"))
        #expect(HTMLMail.isTrackingPixel("<img src=\"x\" style=\"display:none\">"))
        #expect(HTMLMail.isTrackingPixel("<img src='x' style='width:1px;height:1px;'>"))
        #expect(!HTMLMail.isTrackingPixel("<img src=\"x\" width=\"16\" height=\"16\">"))
    }

    @Test func theDocumentBlocksRemoteContentUntilAsked() {
        let blocked = HTMLMail.document("<p>x</p>", allowRemote: false, dark: false)
        #expect(blocked.hasPrefix("<meta http-equiv=\"Content-Security-Policy\""))
        #expect(blocked.contains("img-src data: hearth-cid:;"))
        #expect(blocked.contains("script-src 'none'"))
        #expect(!blocked.contains("img-src *"))
        #expect(HTMLMail.document("<p>x</p>", allowRemote: true, dark: false).contains("img-src * data:"))
        // dark: the mail's own colours kept, else dark text colours
        #expect(HTMLMail.document("<p>x</p>", allowRemote: false, dark: true).contains("color:#E8E8E8"))
        #expect(!HTMLMail.document("<td bgcolor=\"#fff\">x</td>", allowRemote: false, dark: true).contains("color:#E8E8E8"))
        #expect(HTMLMail.contentId(of: URL(string: "hearth-cid:logo@x")!) == "logo@x")
        #expect(HTMLMail.contentId(of: URL(string: "https://x")!) == nil)
        var m = MailMessage(uid: 1)
        m.from = "Ann Example <Ann@Example.com>"
        #expect(HTMLMail.senderKey(m) == "ann@example.com")
    }

    // MARK: notes and calendar from a message

    @Test func aMessageAsANote() {
        var m = MailMessage(uid: 42)
        m.subject = "Lunch"; m.from = "Ann <ann@example.com>"; m.to = "me@x"; m.date = "2026-12-29T09:00:00Z"
        m.text = "See you at noon."; m.messageId = "<a@b>"
        m.attachments = [MailAttachment(index: 1, name: "menu.pdf")]
        let b = MailToNote.body(m, mailbox: "INBOX")
        #expect(MailToNote.title(m) == "Lunch")
        #expect(b.contains("**From:** Ann <ann@example.com>"))
        #expect(b.contains("See you at noon."))
        #expect(b.contains("Attachments: menu.pdf"))
        #expect(b.contains("From mail: INBOX, message 42, Message-ID <a@b>"))
        m.subject = nil; m.text = nil
        #expect(MailToNote.title(m) == "(no subject)")
        #expect(MailToNote.body(m, mailbox: "INBOX").contains("(the message has no text)"))
    }

    @Test func datesInPlainWords() {
        #expect(found("tomorrow 3pm") == .init(day: day(2026, 12, 30), time: t(15)))
        #expect(found("today at 10:30") == .init(day: day(2026, 12, 29), time: t(10, 30)))
        #expect(found("tonight") == .init(day: day(2026, 12, 29), time: t(19)))
        #expect(found("31 Dec") == .init(day: day(2026, 12, 31), time: nil))
        #expect(found("Dec 31, 2027 at 9:15 am") == .init(day: day(2027, 12, 31), time: t(9, 15)))
        #expect(found("Friday 2 pm") == .init(day: day(2027, 1, 1), time: t(14)))
        #expect(found("next Tuesday") == .init(day: day(2027, 1, 5), time: nil))
        #expect(found("on Tuesday") == .init(day: day(2026, 12, 29), time: nil))
        #expect(found("12/31") == .init(day: day(2026, 12, 31), time: nil))
        #expect(found("1/15/27 noon") == .init(day: day(2027, 1, 15), time: t(12)))
        #expect(found("2027-02-03 15:00") == .init(day: day(2027, 2, 3), time: t(15)))
        // a date gone more than two months: next year's
        #expect(found("March 3") == .init(day: day(2027, 3, 3), time: nil))
        // a time alone: today's, tomorrow's once past
        #expect(found("call at 4pm") == .init(day: day(2026, 12, 29), time: t(16)))
        #expect(found("call at 8am") == .init(day: day(2026, 12, 30), time: t(8)))
        #expect(found("3pm on Friday") == .init(day: day(2027, 1, 1), time: t(15)))
        #expect(found("nothing here") == nil)
        #expect(found("31 Feb") == nil)
    }

    @Test func aMessageAsACalendarEntryByRules() {
        var m = MailMessage(uid: 7)
        m.subject = "Re: Review 31 Dec"
        m.from = "Bob <bob@x>"
        m.text = "Let us meet 31 Dec, 9:30 am.\n\nOn Mon, Bob wrote:\n> tomorrow 3pm?"
        let p = MailToEvent.byRules(m, now: Self.now, calendar: Self.utc)
        #expect(p.title == "Review 31 Dec")
        #expect(!p.allDay)
        #expect(p.start == Self.utc.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 30)))
        #expect(p.notes?.contains("From: Bob <bob@x>") == true)
        #expect(p.notes?.contains("tomorrow 3pm") == false)
        m.subject = "Hello"; m.text = "No date at all."
        let none = MailToEvent.byRules(m, now: Self.now, calendar: Self.utc)
        #expect(none.start == nil)
        #expect(!none.allDay)
        m.text = "See you Friday."
        #expect(MailToEvent.byRules(m, now: Self.now, calendar: Self.utc).allDay)
        #expect(MailToEvent.eventTitle("Fwd: RE: Dinner") == "Dinner")
    }

    @Test func theSuggestionOfAMessage() throws {
        let data = Data(#"{"items":[{"token":"t1","title":"Dinner at Ann's","when":"2027-01-24 19:00","where":"Main St 3","sender":"ann@example.com","subject":"Dinner?","dated":true,"message_id":"<a1@example.com>","mailbox":"INBOX","uid":4120},{"token":"t2","title":"Pickup","when":"2027-01-25","message_id":null,"mailbox":null,"uid":null}]}"#.utf8)
        let items = try JSONCoding.decoder.decode(CalSuggestionList.self, from: data).items
        #expect(MailToEvent.match(messageId: "<A1@example.com>", mailbox: "Archive", uid: 1, in: items)?.token == "t1")
        #expect(MailToEvent.match(messageId: nil, mailbox: "INBOX", uid: 4120, in: items)?.token == "t1")
        #expect(MailToEvent.match(messageId: "<other@x>", mailbox: "INBOX", uid: 1, in: items) == nil)
        let p = MailToEvent.fromSuggestion(items[0], message: nil, calendar: Self.utc)
        #expect(p.title == "Dinner at Ann's")
        #expect(p.location == "Main St 3")
        #expect(p.suggestion == "t1")
        #expect(!p.allDay)
        #expect(p.start == Self.utc.date(from: DateComponents(year: 2027, month: 1, day: 24, hour: 19)))
        let d = MailToEvent.fromSuggestion(items[1], message: nil, calendar: Self.utc)
        #expect(d.allDay)
    }

    @Test func savingASuggestionSendsTheEditedFields() async throws {
        let api = HostStub.api("sugg.example") { req, _ in
            #expect(req.url?.path == "/api/v1/calendar/suggestions/t1/save")
            return (201, [:], Self.json(["calendar": "personal", "file": "x.ics", "title": "Dinner"]))
        }
        _ = try await api.saveSuggestion("t1", edits: SuggestionEdits(title: "Dinner", start: "2027-01-24T19:30:00Z", allDay: false))
        let b = HostStub.lastBody("sugg.example")
        #expect(b["title"] as? String == "Dinner")
        #expect(b["all_day"] as? Bool == false)
        #expect(b["location"] == nil)
    }
}
