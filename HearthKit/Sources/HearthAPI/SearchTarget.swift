import Foundation

/// Where a search hit leads in the app: a message, a note or a drive item by id; anything else (a calendar event, a
/// contact) opens the hit's own link in the browser.
public enum SearchTarget: Sendable, Equatable {
    case mail(mailbox: String, uid: Int64)
    case note(id: Int64)
    case file(id: Int64)
    case folder(id: Int64)
    /// A card of the address book (`contacts.<bd>/c/<uid>`).
    case contact(uid: String)
    /// An event, by its calendar and file (the CalDAV path the calendar hit links to ends in them).
    case event(calendar: String, file: String)
    case web(URL)
    case none
}

extension SearchHit {
    /// What the hit opens. The search app's links are the apps' own addresses: a note `notes.<bd>/n/<id>`, a drive
    /// item `drive.<bd>/d/<id>` or `/f/<id>` (by id, never by name), a message by its folder and UID.
    public var target: SearchTarget {
        if kind == "mail" || folder != nil || mailbox != nil, let t = mailTarget { return .mail(mailbox: t.mailbox, uid: t.uid) }
        // the handles the suite gives each hit (hearthd 0.120.0): no link read
        switch kind {
        case "note": if let h = handle, let id = Int64(h) { return .note(id: id) }
        case "file": if let h = handle, let id = Int64(h) { return .file(id: id) }
        case "folder": if let h = handle, let id = Int64(h) { return .folder(id: id) }
        case "contact": if let u = uidText ?? handle, !u.isEmpty { return .contact(uid: u) }
        case "event": if let c = calendarId, !c.isEmpty, let f = file, !f.isEmpty { return .event(calendar: c, file: f) }
        default: break
        }
        let url = self.url.flatMap(URL.init(string:))
        let parts = url?.path.split(separator: "/").map(String.init) ?? []
        if parts.count == 2, let id = Int64(parts[1]) {
            switch (kind, parts[0]) {
            case ("note", "n"): return .note(id: id)
            case ("folder", "d"), ("folder", "f"): return .folder(id: id)
            case ("file", "d"), ("file", "f"): return .file(id: id)
            default: break
            }
        }
        if kind == "contact", parts.count == 2, parts[0] == "c", !parts[1].isEmpty { return .contact(uid: parts[1]) }
        if kind == "event", parts.count >= 2, let file = parts.last, file.hasSuffix(".ics") { return .event(calendar: parts[parts.count - 2], file: file) }
        if let url, url.scheme == "https" || url.scheme == "http" { return .web(url) }
        return .none
    }

    /// The snippet as plain text: the search app marks the words found with `<b>` and escapes the rest as HTML.
    public var plainSnippet: String? {
        guard let snippet else { return nil }
        var s = snippet.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s
    }
}
