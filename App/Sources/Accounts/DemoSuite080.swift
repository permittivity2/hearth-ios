import Foundation
import HearthAPI

/// `-HearthDemoSuite`, 0.8.0's abilities: a message with HTML (an inline image by its Content-ID, a remote image, a
/// tracking pixel, a link) and two attachments; the unread ones of INBOX from the suite (`unseen=1`); a drive with
/// folders, mkdir, uploads, copy and move (a name taken refuses a move until `on_conflict=rename`; a copy over the
/// quota answers 507); the account's space; a calendar AI suggestion for one message; notes made from mail. Never used
/// otherwise.
extension DemoSuiteProtocol {
    struct DriveRow { var id: Int64; var parent: Int64?; var name: String; var isDir: Bool; var size: Int64 }
    struct Bytes { let data: Data; let type: String }

    nonisolated(unsafe) static var drive: [DriveRow] = [
        DriveRow(id: 10, parent: nil, name: "Albums", isDir: true, size: 0),
        DriveRow(id: 11, parent: nil, name: "Docs", isDir: true, size: 0),
        DriveRow(id: 20, parent: nil, name: "a.jpg", isDir: false, size: 1200),
        DriveRow(id: 21, parent: nil, name: "big.iso", isDir: false, size: 3_000_000_000),
        DriveRow(id: 22, parent: 10, name: "a.jpg", isDir: false, size: 900),
    ]
    nonisolated(unsafe) static var nextDriveId: Int64 = 100
    nonisolated(unsafe) static var notes: [Int64: [String: Any]] = [:]
    nonisolated(unsafe) static var savedSuggestion: [String: Any]?

    nonisolated(unsafe) static let htmlMessage: [String: Any] = [
        "uid": 99, "mailbox": "INBOX", "from": "Sender 2 <sender2@example.net>", "from_address": "sender2@example.net",
        "to": "annabelle.longname@example.net", "subject": "Lunch on Friday?", "date": "2026-12-26T09:00:00Z",
        "message_id": "<demo-99@example.net>",
        "text": "Lunch on Friday at 12:30? The menu is attached.\nhttps://www.example.com/menu",
        "html": """
        <html><head><style>.big{font-size:20px}</style><script>document.write('evil')</script></head><body>
        <p class="big">Lunch on <b>Friday</b> at 12:30?</p>
        <p><img src="cid:logo@demo" alt="Demo logo" width="40" height="40"></p>
        <p><img src="https://images.example.com/banner.jpg" alt="Banner from the internet"></p>
        <img src="https://track.example.com/open.gif" width="1" height="1">
        <p><a href="https://www.example.com/menu">See the menu</a></p>
        </body></html>
        """,
        "html_truncated": false,
        "attachments": [
            ["index": 1, "name": "logo.png", "type": "image/png", "size": 70, "content_id": "logo@demo", "inline": true],
            ["index": 2, "name": "menu.pdf", "type": "application/pdf", "size": 401, "content_id": NSNull(), "inline": false],
            ["index": 3, "name": "notes.txt", "type": "text/plain", "size": 12, "content_id": NSNull(), "inline": false],
        ],
    ]

    static let pdf = Data("%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj 2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj 3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n".utf8)

    static func row(_ r: DriveRow, renamed: Bool? = nil, source: Int64? = nil) -> [String: Any] {
        var d: [String: Any] = ["id": r.id, "parent_id": r.parent.map { $0 as Any } ?? NSNull(), "name": r.name, "is_dir": r.isDir,
                                "kind": r.isDir ? "folder" : (r.name.hasSuffix(".jpg") ? "image" : "file"), "size": r.isDir ? NSNull() : r.size,
                                "modified": "2026-12-28T10:00:00Z"]
        if let renamed { d["renamed"] = renamed }
        if let source { d["source_id"] = source }
        return d
    }

    static func names(in parent: Int64?) -> Set<String> { Set(drive.filter { $0.parent == parent }.map(\.name)) }

    static func route080(_ method: String, _ path: String, _ q: [String: String], _ body: Data) -> (Int, Any)? {
        let parts = path.split(separator: "/").map(String.init)
        switch (method, path) {
        case ("GET", "/api/v1/mail/messages/99"): return (200, htmlMessage)
        case ("GET", "/api/v1/mail/messages") where q["unseen"] == "1":
            let items: [[String: Any]] = [
                ["uid": 100, "from": "Sender 1 <sender1@example.net>", "subject": "Quarterly numbers", "date": "2026-12-27T09:00:00Z", "flags": ["seen": false]],
                ["uid": 99, "from": "Sender 2 <sender2@example.net>", "subject": "Lunch on Friday?", "date": "2026-12-26T09:00:00Z", "flags": ["seen": false]],
                ["uid": 98, "from": "Sender 3 <sender3@example.net>", "subject": "Your order has shipped", "date": "2026-12-25T09:00:00Z", "flags": ["seen": false]],
                ["uid": 60, "from": "Old <old@example.net>", "subject": "An old unread one from the suite", "date": "2026-11-01T09:00:00Z", "flags": ["seen": false]],
            ]
            return (200, ["mailbox": "INBOX", "items": items, "total": items.count, "next": NSNull()])
        case ("GET", "/api/v1/account"):
            return (200, ["email": "annabelle.longname@example.net", "account_id": 1,
                          "space": ["mail": ["used_bytes": 2_362_232_012, "used_mb": 2253, "limit_mb": 102_400, "unlimited": false, "own_limit": false, "percent": 2.2, "over": false, "messages": 4210, "counted_at": "2026-12-28T10:40:00Z"],
                                    "drive": ["used_bytes": 1_288_490_188, "used_mb": 1229, "limit_mb": 0, "unlimited": true, "own_limit": true, "percent": NSNull(), "over": false, "files": 312, "counted_at": "2026-12-28T10:44:00Z"],
                                    "counted_at": "2026-12-28T10:40:00Z"]])
        case ("GET", "/api/v1/calendar/suggestions"):
            if savedSuggestion != nil { return (200, ["items": [], "total": 0]) }
            return (200, ["items": [["token": "s99", "title": "Lunch with Sender 2", "when": "2027-01-01 12:30", "where": "The corner cafe", "kind": "meal", "why": "the mail names a day and a time",
                                     "sender": "sender2@example.net", "subject": "Lunch on Friday?", "dated": true, "message_id": "<demo-99@example.net>", "mailbox": "INBOX", "uid": 99]], "total": 1])
        case ("POST", "/api/v1/calendar/suggestions/s99/save"):
            savedSuggestion = json(body)
            return (201, ["calendar": "personal", "file": "s99.ics", "title": json(body)["title"] ?? "Lunch", "start": json(body)["start"] ?? "2027-01-01T12:30:00Z"])
        case ("POST", "/api/v1/notes"):
            let b = json(body); let id = Int64(500 + notes.count + 1)
            let n: [String: Any] = ["note_id": id, "title": b["title"] ?? "", "body": b["body"] ?? "", "format": "markdown", "revision": 1,
                                    "created_at": "2026-12-29T10:00:00Z", "updated_at": "2026-12-29T10:00:00Z"]
            notes[id] = n
            return (201, n)
        case ("GET", "/api/v1/notes"):
            return (200, ["notes": notes.keys.sorted(by: >).compactMap { notes[$0] }])
        case ("GET", "/api/v1/drive/list"):
            let parent = q["id"].flatMap { Int64($0) }
            if let parent, !drive.contains(where: { $0.id == parent && $0.isDir }) { return err(404, "no such folder") }
            let items = drive.filter { $0.parent == parent }.map { row($0) }
            return (200, ["items": items, "total": items.count, "truncated": false])
        case ("POST", "/api/v1/drive/mkdir"):
            let b = json(body); let parent = (b["id"] as? NSNumber)?.int64Value
            let name = b["name"] as? String ?? "Folder"
            if names(in: parent).contains(where: { $0.lowercased() == name.lowercased() }) { return err(409, "A folder called \(name) is there already.") }
            nextDriveId += 1
            drive.append(DriveRow(id: nextDriveId, parent: parent, name: name, isDir: true, size: 0))
            return (201, ["ok": true, "id": nextDriveId, "parent_id": parent.map { $0 as Any } ?? NSNull(), "notice": "Folder \(name) created."])
        case ("POST", "/api/v1/drive/upload"):
            let text = String(decoding: body, as: UTF8.self)
            var parent: Int64?
            if let r = text.range(of: "name=\"id\"\r\n\r\n") { parent = Int64(text[r.upperBound...].prefix { $0.isNumber }) }
            var name = "upload.bin"
            if let r = text.range(of: "filename=\"") { name = String(text[r.upperBound...].prefix { $0 != "\"" }) }
            // an upload replaces a file of the same name (the app numbers its own)
            drive.removeAll { $0.parent == parent && $0.name == name }
            nextDriveId += 1
            drive.append(DriveRow(id: nextDriveId, parent: parent, name: name, isDir: false, size: 10))
            return (200, ["uploaded": 1, "notice": "\(name) uploaded."])
        case ("POST", "/api/v1/drive/copy"), ("POST", "/api/v1/drive/move"):
            let b = json(body)
            let ids = (b["ids"] as? [NSNumber] ?? []).map(\.int64Value)
            let to = (b["to_id"] as? NSNumber)?.int64Value
            let copy = path.hasSuffix("copy")
            let rename = b["on_conflict"] as? String == "rename"
            let targetName = to.flatMap { t in drive.first { $0.id == t }?.name } ?? "Drive"
            if copy, ids.contains(21) { return err(507, "the copy (2.8 GB) would take you over your quota of 1 GB: 1.2 MB left") }
            var items: [[String: Any]] = [], failed: [[String: Any]] = [], done: [Int64] = []
            for id in ids {
                guard let i = drive.firstIndex(where: { $0.id == id }) else { continue }
                var r = drive[i]
                let orig = r.name
                let taken = names(in: to).subtracting(copy || r.parent != to ? [] : [r.name])
                var name = r.name
                if taken.contains(name) {
                    if !copy && !rename {
                        failed.append(["rel": r.name, "name": r.name, "why": "there is already something called \(r.name) there", "status": 409]); continue
                    }
                    name = FileNames.free(r.name, taken: taken)
                }
                if copy {
                    nextDriveId += 1
                    let c = DriveRow(id: nextDriveId, parent: to, name: name, isDir: r.isDir, size: r.size)
                    drive.append(c); done.append(c.id)
                    items.append(row(c, renamed: name != r.name, source: r.id))
                } else {
                    r.parent = to; r.name = name; drive[i] = r; done.append(r.id)
                    items.append(row(r, renamed: name != orig))
                }
            }
            if !copy && ids.count == 1 && done.isEmpty, let f = failed.first { return err(409, "There is already something called \(f["name"] ?? "") there.") }
            let verb = copy ? "copied" : "moved"
            return (200, ["ok": !done.isEmpty, "ids": done, "failed": failed, "items": items, "to_id": to.map { $0 as Any } ?? NSNull(),
                          "notice": done.isEmpty ? "Nothing \(verb)." : "\(done.count) item\(done.count == 1 ? "" : "s") \(verb) to \(targetName)."])
        default: break
        }
        // the other demo messages, plain text (the long press reads them whole)
        if method == "GET", parts.count == 5, parts[2] == "mail", parts[3] == "messages", let uid = Int(parts[4]), (95...98).contains(uid) {
            let subjects = [98: "Your order has shipped", 97: "Minutes of the meeting", 96: "", 95: ""]
            return (200, ["uid": uid, "mailbox": "INBOX", "from": "Sender \(101 - uid) <sender\(101 - uid)@example.net>", "subject": subjects[uid] ?? "",
                          "date": "2026-12-25T09:00:00Z", "message_id": "<demo-\(uid)@example.net>",
                          "text": uid == 98 ? "It arrives tomorrow 3pm. Track it on the site." : "The minutes are below.\n\n> quoted 31 Dec"])
        }
        // the HTML message's parts
        if method == "GET", parts.count == 7, parts[2] == "mail", parts[4] == "99", parts[5] == "attachments", let n = Int(parts[6]) {
            switch n {
            case 1: return (200, Bytes(data: dot ?? Data(), type: "image/png"))
            case 2: return (200, Bytes(data: pdf, type: "application/pdf"))
            default: return (200, Bytes(data: Data("Lunch notes\n".utf8), type: "text/plain"))
            }
        }
        if parts.count == 4, parts[2] == "notes", let id = Int64(parts[3]) {
            guard var n = notes[id] else { return err(404, "no such note") }
            if method == "PUT" {
                for (k, v) in json(body) where k != "revision" { n[k] = v }
                n["revision"] = ((n["revision"] as? Int) ?? 1) + 1
                notes[id] = n
            }
            return (200, n)
        }
        return nil
    }

    /// The abilities 0.8.0 adds to the demo suite's index (mail-list with `unseen`, drive-move with `to_id`).
    static let abilities080: [Ability] = [
        Ability(id: "mail-list", path: "/api/v1/mail/messages", params: ["mailbox", "limit", "before", "q", "unseen"]),
        Ability(id: "drive-move", method: "POST", path: "/api/v1/drive/move", params: ["paths", "ids", "to", "to_id", "on_conflict"]),
        Ability(id: "drive-copy", method: "POST", path: "/api/v1/drive/copy", params: ["paths", "ids", "to", "to_id"]),
        Ability(id: "drive-upload", method: "POST", path: "/api/v1/drive/upload"),
        Ability(id: "drive-mkdir", method: "POST", path: "/api/v1/drive/mkdir"),
        Ability(id: "notes-create", method: "POST", path: "/api/v1/notes"),
        Ability(id: "notes-update", method: "PUT", path: "/api/v1/notes/:id"),
        Ability(id: "mail-attachment", path: "/api/v1/mail/messages/:uid/attachments/:n"),
        Ability(id: "calendar-suggestions", path: "/api/v1/calendar/suggestions"),
        Ability(id: "save-suggestion", method: "POST", path: "/api/v1/calendar/suggestions/:token/save"),
        Ability(id: "dismiss-suggestion", method: "POST", path: "/api/v1/calendar/suggestions/:token/dismiss"),
    ]
}
