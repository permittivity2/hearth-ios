import Foundation
import HearthAPI

/// `-HearthDemoSuite -HearthDemo090`: 0.9.0's abilities on the made-up suite -- mail-move and mail-delete answering
/// the new UID (an Undo moves it back; "Your order has shipped" is refused in the suite's words), save-suggestion
/// with `calendar`, calendar-suggestions by message (the whole list is answered empty, so only a filtered ask finds
/// the suggestion), uploads with `on_conflict=rename` (the suite numbers a name taken). Never used otherwise.
extension DemoSuiteProtocol {
    nonisolated(unsafe) static var v090 = false
    nonisolated(unsafe) static var nextMailUid: Int64 = 300
    /// The subjects of the demo INBOX by UID (DemoAccounts' copy), for a refusal by subject.
    static let refusedMove: Int64 = 98

    static func route090(_ method: String, _ path: String, _ q: [String: String], _ body: Data) -> (Int, Any)? {
        guard v090 else { return nil }
        let parts = path.split(separator: "/").map(String.init)   // api v1 mail messages <uid> [move]
        if method == "POST", parts.count == 6, parts[2] == "mail", parts[3] == "messages", parts[5] == "move", let uid = Int64(parts[4]) {
            let b = json(body)
            if uid == refusedMove { return err(403, "The mail server refused to move that message (demo)") }
            nextMailUid += 1
            return (200, ["uid": uid, "mailbox": b["mailbox"] ?? "INBOX", "to": b["to"] ?? "Archive", "new_uid": nextMailUid])
        }
        if method == "POST", parts.count == 6, parts[2] == "mail", parts[3] == "messages", parts[5] == "flags", let uid = Int64(parts[4]) {
            let b = json(body)
            return (200, ["uid": uid, "flags": ["seen": b["seen"] ?? false, "flagged": b["flagged"] ?? false]])
        }
        if method == "DELETE", parts.count == 5, parts[2] == "mail", parts[3] == "messages", let uid = Int64(parts[4]) {
            if uid == refusedMove { return err(403, "The mail server refused to move that message (demo)") }
            let from = q["mailbox"] ?? "INBOX"
            if from == "Trash" { return (200, ["uid": uid, "mailbox": from, "trashed": false, "deleted": true]) }
            nextMailUid += 1
            return (200, ["uid": uid, "mailbox": from, "trashed": true, "to": "Trash", "new_uid": nextMailUid, "deleted": false])
        }
        switch (method, path) {
        case ("GET", "/api/v1/calendar/suggestions"):
            let mine = q["message_id"] == "<demo-99@example.net>" || (q["uid"] == "99" && q["mailbox"] == "INBOX")
            if savedSuggestion != nil || !mine { return (200, ["items": [], "total": 0]) }
            return (200, ["items": [["token": "s99", "title": "Lunch with Sender 2", "when": "2027-01-01 12:30", "where": "The corner cafe", "kind": "meal", "why": "the mail names a day and a time",
                                     "sender": "sender2@example.net", "subject": "Lunch on Friday?", "dated": true, "message_id": "<demo-99@example.net>", "mailbox": "INBOX", "uid": 99]], "total": 1])
        case ("POST", "/api/v1/calendar/suggestions/s99/save"):
            let b = json(body)
            savedSuggestion = b
            let cal = b["calendar"] as? String ?? "personal"
            return (201, ["calendar": cal, "file": "s99.ics", "title": b["title"] ?? "Lunch", "start": b["start"] ?? "2027-01-01T12:30:00Z"])
        case ("POST", "/api/v1/drive/upload"):
            let text = String(decoding: body, as: UTF8.self)
            var parent: Int64?
            if let r = text.range(of: "name=\"id\"\r\n\r\n") { parent = Int64(text[r.upperBound...].prefix { $0.isNumber }) }
            var name = "upload.bin"
            if let r = text.range(of: "filename=\"") { name = String(text[r.upperBound...].prefix { $0 != "\"" }) }
            var mode = "replace"
            if let r = text.range(of: "name=\"on_conflict\"\r\n\r\n") { mode = String(text[r.upperBound...].prefix { $0.isLetter }) }
            let requested = name
            if names(in: parent).contains(name) {
                switch mode {
                case "rename": name = FileNames.free(name, taken: names(in: parent))
                case "fail": return err(409, "There is already something called \(name) there (on_conflict=fail): nothing was uploaded.")
                default: drive.removeAll { $0.parent == parent && $0.name == name }
                }
            }
            nextDriveId += 1
            let row = DriveRow(id: nextDriveId, parent: parent, name: name, isDir: false, size: 10)
            drive.append(row)
            var item = Self.row(row, renamed: name != requested)
            item["requested_name"] = requested
            return (200, ["ok": true, "uploaded": 1, "notice": "\(name) uploaded.", "items": [item], "on_conflict": mode])
        default:
            return nil
        }
    }

    /// The abilities 0.9.0 adds to the demo suite's index (with `-HearthDemo090`).
    static let abilities090: [Ability] = [
        Ability(id: "mail-move", method: "POST", path: "/api/v1/mail/messages/:uid/move", params: ["uid", "mailbox", "to"]),
        Ability(id: "mail-delete", method: "DELETE", path: "/api/v1/mail/messages/:uid", params: ["uid", "mailbox"]),
        Ability(id: "drive-upload", method: "POST", path: "/api/v1/drive/upload", params: ["id", "dir", "file", "on_conflict"]),
        Ability(id: "calendar-suggestions", path: "/api/v1/calendar/suggestions", params: ["message_id", "uid", "mailbox"]),
        Ability(id: "save-suggestion", method: "POST", path: "/api/v1/calendar/suggestions/:token/save",
                params: ["token", "calendar", "title", "start", "end", "location", "all_day", "description"]),
    ]
}
