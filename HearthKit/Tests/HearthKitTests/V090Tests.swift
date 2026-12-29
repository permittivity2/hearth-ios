import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

/// 0.9.0: the suite's new fields (hearthd 0.124.0) -- inline by the suite's rule, a calendar for save-suggestion,
/// one message's suggestions, `on_conflict=rename` on uploads -- and the move's answer an Undo needs, the moved
/// messages a late list answer never brings back, the swipe actions.
struct V090Tests {
    static func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    func query(_ req: URLRequest) -> [String: String] {
        Dictionary((URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }
    func index(_ abilities: [Ability]) -> AbilityIndex { AbilityIndex(abilities: abilities) }

    // MARK: 1a inline

    @Test func inlineIsTheSuitesWord() throws {
        let data = Data(#"{"uid":5,"html":"<p><img src=\"cid:a@x\"></p>","attachments":[{"index":1,"name":"a.png","content_id":"a@x","inline":true},{"index":2,"name":"b.png","content_id":"b@x","inline":false},{"index":3,"name":"c.pdf","content_id":null,"inline":true}]}"#.utf8)
        let m = try JSONCoding.decoder.decode(MailMessage.self, from: data)
        // 1: inline with a Content-ID (the HTML's); 2: not inline (a file even with a Content-ID); 3: no Content-ID
        #expect(m.fileAttachments.map(\.index) == [2, 3])
        #expect(m.attachments?[0].isShownByHTML == true)
        #expect(m.attachments?[1].isShownByHTML == false)
        // no HTML: every part a file
        var text = m; text.html = nil
        #expect(text.fileAttachments.count == 3)
    }

    // MARK: 1b save into a calendar

    @Test func saveSuggestionSendsTheCalendarOnlyWhenGiven() async throws {
        let api = HostStub.api("cal90.example") { _, _ in (201, [:], Self.json(["calendar": "work", "file": "x.ics"])) }
        try await api.saveSuggestion("t1", edits: SuggestionEdits(title: "Dinner", calendar: "work"))
        #expect(HostStub.lastBody("cal90.example")["calendar"] as? String == "work")
        try await api.saveSuggestion("t1", edits: SuggestionEdits(title: "Dinner"))
        #expect(HostStub.lastBody("cal90.example")["calendar"] == nil)
        #expect(!index([Ability(id: "save-suggestion", method: "POST", path: "/api/v1/calendar/suggestions/:token/save", params: ["token", "title"])]).saveSuggestionTakesCalendar)
        #expect(index([Ability(id: "save-suggestion", method: "POST", path: "/api/v1/calendar/suggestions/:token/save", params: ["token", "calendar", "title"])]).saveSuggestionTakesCalendar)
    }

    // MARK: 1c one message's suggestions

    @Test func suggestionsForOneMessage() async throws {
        let api = HostStub.api("sug90.example") { req, _ in
            let q = query(req)
            let hit = q["message_id"] == "<m1@x>" || (q["uid"] == "7" && q["mailbox"] == "INBOX")
            return (200, [:], Self.json(["items": hit ? [["token": "t1", "title": "Lunch", "dated": true, "message_id": "<m1@x>", "mailbox": "INBOX", "uid": 7]] : [], "total": hit ? 1 : 0]))
        }
        let byId = try await api.calendarSuggestions(messageId: "<m1@x>", uid: 7, mailbox: "INBOX")
        #expect(byId.map(\.token) == ["t1"])
        var q = query(HostStub.requests("sug90.example").last!.0)
        #expect(q["message_id"] == "<m1@x>" && q["uid"] == nil)   // the Message-ID alone when there is one
        let byUid = try await api.calendarSuggestions(messageId: nil, uid: 7, mailbox: "INBOX")
        #expect(byUid.count == 1)
        q = query(HostStub.requests("sug90.example").last!.0)
        #expect(q["uid"] == "7" && q["mailbox"] == "INBOX" && q["message_id"] == nil)
        #expect(try await api.calendarSuggestions(messageId: "<other@x>", uid: nil, mailbox: nil).isEmpty)
        #expect(!index([Ability(id: "calendar-suggestions", path: "/api/v1/calendar/suggestions")]).suggestionsByMessage)
        #expect(index([Ability(id: "calendar-suggestions", path: "/api/v1/calendar/suggestions", params: ["message_id", "uid", "mailbox"])]).suggestionsByMessage)
    }

    // MARK: 1d uploads: the suite numbers a name taken

    @Test func uploadAsksForRenameAndReadsTheName() async throws {
        let api = HostStub.api("up90.example") { _, _ in
            (200, [:], Self.json(["ok": true, "uploaded": 1, "items": [["id": 9, "name": "menu (2).pdf", "size": 3, "renamed": true, "requested_name": "menu.pdf"]], "on_conflict": "rename"]))
        }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("up90-\(UUID().uuidString).pdf")
        try Data("pdf".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        let r = try await api.driveUpload(parent: 4, name: "menu.pdf", mimeType: "application/pdf", file: f, onConflict: "rename")
        let body = String(decoding: HostStub.requests("up90.example").last!.1, as: UTF8.self)
        #expect(body.contains("name=\"on_conflict\"\r\n\r\nrename"))
        #expect(r.items?.first?.name == "menu (2).pdf")
        #expect(r.items?.first?.wasRenamed == true)
        #expect(r.items?.first?.requestedName == "menu.pdf")
        // an older suite: no field sent, an answer without items still reads
        _ = try await api.driveUpload(parent: 4, name: "menu.pdf", mimeType: "application/pdf", file: f)
        #expect(!String(decoding: HostStub.requests("up90.example").last!.1, as: UTF8.self).contains("on_conflict"))
        #expect(try decode(DriveUploadResult.self, #"{"uploaded":1,"notice":"1 file uploaded."}"#).items == nil)
    }

    @Test func uploadInPartsDecidesAtTheFinish() async throws {
        let api = HostStub.api("parts90.example") { req, _ in
            let p = req.url!.path
            if p == "/api/v1/drive/uploads" { return (201, [:], Self.json(["upload_id": "u1", "part_size": 4, "parts": 2])) }
            if p.hasSuffix("/finish") { return (200, [:], Self.json(["ok": true, "id": 61, "name": "big (2).bin", "size": 6, "is_dir": false, "renamed": true, "requested_name": "big.bin", "on_conflict": "rename"])) }
            return (200, [:], Self.json(["ok": true]))
        }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("parts90-\(UUID().uuidString).bin")
        try Data("abcdef".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        let item = try await ChunkedUploader(api: api).upload(file: f, name: "big.bin", parent: nil, onConflict: "rename")
        let reqs = HostStub.requests("parts90.example")
        let start = (try? JSONSerialization.jsonObject(with: reqs.first!.1)) as? [String: Any]
        #expect(start?["on_conflict"] as? String == "rename")
        let finish = (try? JSONSerialization.jsonObject(with: reqs.last!.1)) as? [String: Any]
        #expect(reqs.last!.0.url!.path.hasSuffix("/finish"))
        #expect(finish?["on_conflict"] as? String == "rename")
        #expect(item.name == "big (2).bin" && item.wasRenamed && item.requestedName == "big.bin")
        let ix = index([Ability(id: "drive-upload", method: "POST", path: "/api/v1/drive/upload", params: ["id", "file", "on_conflict"]),
                        Ability(id: "drive-upload-finish", method: "POST", path: "/api/v1/drive/uploads/:upload_id/finish", params: ["upload_id", "on_conflict"])])
        #expect(ix.uploadTakesOnConflict && ix.chunkedUploadTakesOnConflict)
        #expect(!index([Ability(id: "drive-upload", method: "POST", path: "/api/v1/drive/upload", params: ["id", "file"])]).uploadTakesOnConflict)
    }

    // MARK: 2 archive: the move's answer, the moved rows

    @Test func theMovesAnswerCarriesTheNewUid() async throws {
        let api = HostStub.api("mv90.example") { req, _ in
            if req.httpMethod == "DELETE" { return (200, [:], Self.json(["uid": 4, "mailbox": "INBOX", "trashed": true, "to": "Trash", "new_uid": 9, "deleted": false])) }
            return (200, [:], Self.json(["uid": 4, "mailbox": "INBOX", "to": "Archive", "new_uid": 88]))
        }
        let r = try await api.mailMove(uid: 4, mailbox: "INBOX", to: "Archive")
        #expect(r.newUid == 88 && r.to == "Archive")
        let d = try await api.mailDelete(uid: 4, mailbox: "INBOX")
        #expect(d.newUid == 9 && d.to == "Trash" && !d.deleted)
        // read leniently: an older or terser answer is still a move that happened
        #expect(try decode(MailMoveResult.self, #"{"ok":true}"#).newUid == nil)
        #expect(try decode(MailMoveResult.self, #"{"new_uid":"12","deleted":1}"#) == MailMoveResult(newUid: 12, deleted: true))
        #expect(try decode(MailMoveResult.self, "true") == MailMoveResult())
    }

    @Test func aLateListNeverBringsAMovedMessageBack() {
        var s = MailState(folders: [Mailbox(name: "INBOX", role: "inbox", messages: 3, unseen: 1), Mailbox(name: "Archive", role: "archive", messages: 0)],
                          pages: ["INBOX": MailPage(mailbox: "INBOX", items: [MailHeader(uid: 3, flags: MailFlags(seen: false)), MailHeader(uid: 2), MailHeader(uid: 1)])])
        let e = s.begin(.move(to: "Archive"), uids: [3], in: "INBOX")
        s.confirm(e, at: Date(timeIntervalSinceNow: -600))   // confirmed long ago: outside the minute's overlay
        #expect(s.wasMovedAway(3, from: "INBOX"))
        // a page asked after the confirmation, from a server that has not caught up
        s.merge(page: MailPage(mailbox: "INBOX", items: [MailHeader(uid: 3), MailHeader(uid: 2), MailHeader(uid: 1)]), for: "INBOX", askedAt: Date())
        #expect(s.items("INBOX").map(\.uid) == [2, 1])
        // a refused move is not remembered: the row comes back with the next page
        let r = s.begin(.move(to: "Archive"), uids: [2], in: "INBOX")
        s.revert(r)
        s.merge(page: MailPage(mailbox: "INBOX", items: [MailHeader(uid: 2), MailHeader(uid: 1)]), for: "INBOX")
        #expect(s.items("INBOX").map(\.uid) == [2, 1])
        // another folder is not touched
        s.merge(page: MailPage(mailbox: "Archive", items: [MailHeader(uid: 3)]), for: "Archive")
        #expect(s.items("Archive").map(\.uid) == [3])
    }

    @Test func undoPutsTheMessageBackUnderItsNewUid() {
        var s = MailState(folders: [Mailbox(name: "INBOX", role: "inbox", messages: 2, unseen: 1), Mailbox(name: "Archive", role: "archive", messages: 0, unseen: 0)],
                          pages: ["INBOX": MailPage(mailbox: "INBOX", items: [MailHeader(uid: 5, subject: "a", flags: MailFlags(seen: false)), MailHeader(uid: 4, subject: "b")])])
        let e = s.begin(.move(to: "Archive"), uids: [5], in: "INBOX")
        s.confirm(e)
        #expect(s.inboxUnread == 0)
        #expect(s.folder("Archive")?.messages == 1)
        var h = e.before[0]; h.uid = 6
        s.putBack(h, in: "INBOX", from: "Archive")
        #expect(s.items("INBOX").map(\.uid) == [6, 4])
        #expect(s.items("INBOX").first?.subject == "a")
        #expect(s.inboxUnread == 1)
        #expect(s.folder("Archive")?.messages == 0)
        s.putBack(h, in: "INBOX", from: "Archive")   // twice: once
        #expect(s.items("INBOX").count == 2)
    }

    @Test func theArchiveFolderIsTheRolesElseArchive() {
        #expect(MailState(folders: [Mailbox(name: "INBOX", role: "inbox"), Mailbox(name: "Old mail", role: "archive")]).archiveFolder == "Old mail")
        // no archive folder at all: "Archive", which mail-move makes
        #expect(MailState(folders: [Mailbox(name: "INBOX", role: "inbox")]).archiveFolder == "Archive")
    }

    // MARK: 3 swipe actions

    @Test func swipeActionsDefaultsAndWords() {
        #expect(SwipeAction.defaultRight == .archive && SwipeAction.defaultLeft == .trash)
        #expect(SwipeAction(stored: nil, fallback: .archive) == .archive)
        #expect(SwipeAction(stored: "flag", fallback: .archive) == .flag)
        #expect(SwipeAction(stored: "read", fallback: .trash) == .readUnread)
        #expect(SwipeAction(stored: "bogus", fallback: .trash) == .trash)
        #expect(SwipeAction.allCases.map(\.rawValue) == ["archive", "trash", "read", "flag", "none"])
        #expect(!SwipeAction.archive.applies(inArchive: true))
        #expect(SwipeAction.archive.applies(inArchive: false))
        #expect(SwipeAction.trash.applies(inArchive: true))
        #expect(!SwipeAction.none.applies(inArchive: false))
        #expect(MoveWords.done(archive: true, count: 1, to: "Archive") == "Archived")
        #expect(MoveWords.done(archive: true, count: 3, to: "Archive") == "3 archived")
        #expect(MoveWords.done(archive: false, count: 1, to: "Trash") == "Moved to Trash")
    }
}
