import Foundation

// 0.8.0: the drive's copy and move, the account's space, the unread filter, the calendar entry an app edits, and the
// pieces of a message the app turns into a note, a calendar entry or a file in the drive -- no UI here.

// MARK: the account's space ("Your space", hearthd 0.122.0)

public struct AccountSpace: Codable, Sendable, Hashable {
    public var mail: SpaceUse?
    public var drive: SpaceUse?
    public var countedAt: String?
    public init(mail: SpaceUse? = nil, drive: SpaceUse? = nil) { self.mail = mail; self.drive = drive }
}

public struct SpaceUse: Codable, Sendable, Hashable {
    public var usedBytes: Int64?
    public var usedMb: Int64?
    /// The limit that holds: the account's own, else the suite's default; 0 with `unlimited`.
    public var limitMb: Int64?
    public var unlimited: LooseBool?
    public var ownLimit: LooseBool?
    public var percent: Double?
    public var over: LooseBool?
    public var messages: Int64?
    public var files: Int64?
    public var countedAt: String?
    public init(usedBytes: Int64?, limitMb: Int64?, unlimited: Bool = false, ownLimit: Bool = false, percent: Double? = nil, over: Bool = false, messages: Int64? = nil, files: Int64? = nil) {
        self.usedBytes = usedBytes; self.limitMb = limitMb; self.unlimited = LooseBool(wrappedValue: unlimited)
        self.ownLimit = LooseBool(wrappedValue: ownLimit); self.percent = percent; self.over = LooseBool(wrappedValue: over)
        self.messages = messages; self.files = files
    }

    public var isUnlimited: Bool { (unlimited?.wrappedValue ?? false) || (limitMb ?? 0) <= 0 }
    public var isOwnLimit: Bool { ownLimit?.wrappedValue ?? false }
    public var isOver: Bool { over?.wrappedValue ?? false }
    public var limitBytes: Int64? { isUnlimited ? nil : (limitMb ?? 0) * 1024 * 1024 }

    /// The bar's fill, 0...1 (nil: no limit, or not counted yet).
    public var fraction: Double? {
        guard let used = usedBytes, let lim = limitBytes, lim > 0 else { return nil }
        if let p = percent { return min(max(p / 100, 0), 1) }
        return min(max(Double(used) / Double(lim), 0), 1)
    }
}

/// The space in plain words: "2.2 GB of 100 GB used (2.2 %)", "3.1 GB used -- no limit", "Not counted yet".
public enum SpaceWords {
    public static func bytes(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return f.string(fromByteCount: n)
    }

    public static func percent(_ p: Double) -> String {
        p < 10 ? String(format: "%.1f %%", p) : String(format: "%.0f %%", p)
    }

    public static func line(_ u: SpaceUse) -> String {
        guard let used = u.usedBytes else { return String(localized: "Not counted yet") }
        if u.isUnlimited { return String(localized: "\(bytes(used)) used. No limit.") }
        let lim = bytes(u.limitBytes ?? 0)
        let p = u.percent ?? (u.fraction ?? 0) * 100
        if u.isOver { return String(localized: "\(bytes(used)) of \(lim): over the limit") }
        return String(localized: "\(bytes(used)) of \(lim) used (\(percent(p)))")
    }

    /// Whose limit it is.
    public static func limitWords(_ u: SpaceUse) -> String {
        if u.isUnlimited { return String(localized: "No limit") }
        return u.isOwnLimit ? String(localized: "Your own limit") : String(localized: "The suite's default limit")
    }
}

// MARK: drive copy and move (hearthd 0.123.0)

public struct DriveCopyMoveRequest: Codable, Sendable, Hashable {
    public var ids: [Int64]
    public var toId: Int64?
    /// The top folder when there is no `to_id`: "".
    public var to: String?
    public var onConflict: String?
    public init(ids: [Int64], toId: Int64?, onConflict: String? = nil) {
        self.ids = ids; self.toId = toId; self.to = toId == nil ? "" : nil; self.onConflict = onConflict
    }
}

public struct DriveFailure: Codable, Sendable, Hashable {
    public var rel: String?
    public var name: String?
    public var why: String?
    public var status: Int?
    /// "a.jpg: there is already something called a.jpg there".
    public var words: String {
        let w = why ?? String(localized: "it could not be done")
        if let n = name, !n.isEmpty { return "\(n): \(w)" }
        return w
    }
}

public struct DriveCopiedItem: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var parentId: Int64?
    public var name: String
    @LooseBool public var isDir: Bool
    public var renamed: LooseBool?
    public var sourceId: Int64?
    public var wasRenamed: Bool { renamed?.wrappedValue ?? false }
}

public struct DriveCopyMoveResult: Codable, Sendable, Hashable {
    public var ok: LooseBool?
    public var ids: [Int64]?
    public var sourceIds: [Int64]?
    public var failed: [DriveFailure]?
    public var notice: String?
    public var items: [DriveCopiedItem]?
    public var toId: Int64?
    /// What to tell the person: the suite's notice, then each item that did not go.
    public var words: String {
        var lines: [String] = []
        if let n = notice, !n.isEmpty { lines.append(n) }
        for f in failed ?? [] { lines.append(f.words) }
        return lines.joined(separator: "\n")
    }
    /// Every failure is a name taken (a move without on_conflict): "Keep both" may move them with new names.
    public var onlyNameClashes: Bool {
        let f = failed ?? []
        return !f.isEmpty && f.allSatisfy { DriveCopyMoveResult.isNameClash($0.why) }
    }
    /// "There is already something called a.jpg there." (not "It is there already.": the item is in that folder).
    public static func isNameClash(_ words: String?) -> Bool { (words ?? "").lowercased().contains("already something called") }
}

extension AbilityIndex {
    public var hasDriveCopy: Bool { has("drive-copy") }
    public var hasDriveMove: Bool { has("drive-move") }
    /// Whether drive-move takes `to_id` and `on_conflict` (hearthd 0.123.0); older suites move by path only.
    public var driveMoveById: Bool { self["drive-move"].map { $0.takes("to_id") } ?? false }
    /// Whether mail-list answers the unread ones only (`unseen=1`, hearthd 0.122.0).
    public var mailListUnseen: Bool { self["mail-list"]?.takes("unseen") ?? false }
    public var canUpload: Bool { has("drive-upload") || hasChunkedUploads }
}

extension SuiteAPI {
    /// drive-copy: new items (new ids) in the folder `toId` (nil: the top); a name taken there becomes "name (2).ext".
    /// 507 over the quota, 413 too big for one copy: the suite's sentence, nothing copied.
    public func driveCopy(ids: [Int64], toId: Int64?) async throws -> DriveCopyMoveResult {
        try await client.send("POST", "/api/v1/drive/copy", body: DriveCopyMoveRequest(ids: ids, toId: toId))
    }

    /// drive-move: a new parent; a name taken there fails the item (409 for one alone) unless `rename`.
    public func driveMove(ids: [Int64], toId: Int64?, rename: Bool = false) async throws -> DriveCopyMoveResult {
        try await client.send("POST", "/api/v1/drive/move", body: DriveCopyMoveRequest(ids: ids, toId: toId, onConflict: rename ? "rename" : nil))
    }

    /// mail-list with `unseen=1`: the unread messages only.
    public func mailList(mailbox: String, unseen: Bool, limit: Int = 50, before: Int64? = nil) async throws -> MailPage {
        var query = [URLQueryItem(name: "mailbox", value: mailbox), URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: String(before))) }
        if unseen { query.append(URLQueryItem(name: "unseen", value: "1")) }
        return try await client.get("/api/v1/mail/messages", query: query)
    }

    /// A folder of the top by its name: found, else made (drive-mkdir). Its id.
    public func driveFolder(named name: String, in parent: Int64? = nil) async throws -> Int64 {
        let list = try await driveList(id: parent)
        if let f = list.items.first(where: { $0.isDir && $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return f.id }
        let made = try await driveMkdir(parent: parent, name: name)
        if let id = made.id { return id }
        let again = try await driveList(id: parent)
        if let f = again.items.first(where: { $0.isDir && $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return f.id }
        throw APIError(status: 500, message: String(localized: "The folder \(name) could not be made."))
    }
}

/// The fields "Edit calendar entry" changed, for save-suggestion.
public struct SuggestionEdits: Codable, Sendable, Hashable {
    public var title: String?
    public var start: String?
    public var end: String?
    public var location: String?
    public var allDay: Bool?
    public var description: String?
    /// The calendar to save into, by its slug (hearthd 0.124.0); nil: the suite's first. Sent only to a suite whose
    /// save-suggestion lists `calendar` (an older one refuses a field it does not take).
    public var calendar: String?
    public init(title: String? = nil, start: String? = nil, end: String? = nil, location: String? = nil, allDay: Bool? = nil, description: String? = nil, calendar: String? = nil) {
        self.title = title; self.start = start; self.end = end; self.location = location; self.allDay = allDay; self.description = description
        self.calendar = calendar
    }
}

// MARK: file names

public enum FileNames {
    /// The name with " (n)" before its extension: "a.pdf" -> "a (2).pdf", "notes" -> "notes (2)", ".bashrc" -> ".bashrc (2)".
    public static func numbered(_ name: String, _ n: Int) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        if ext.isEmpty || stem.isEmpty { return "\(name) (\(n))" }
        return "\(stem) (\(n)).\(ext)"
    }

    /// The first of name, "name (2).ext", "name (3).ext" ... that `taken` does not hold (without regard to case, as the
    /// drive counts a name taken). An upload of a name taken would replace the file: the app numbers it itself.
    public static func free(_ name: String, taken: Set<String>) -> String {
        let lower = Set(taken.map { $0.lowercased() })
        if !lower.contains(name.lowercased()) { return name }
        var n = 2
        while lower.contains(numbered(name, n).lowercased()) { n += 1 }
        return numbered(name, n)
    }

    /// Several names into one folder: each free of the folder's names and of the ones before it.
    public static func freeAll(_ names: [String], taken: Set<String>) -> [String] {
        var t = taken
        return names.map { let f = free($0, taken: t); t.insert(f); return f }
    }
}

// MARK: a message as a note

public enum MailToNote {
    public static func title(_ m: MailMessage) -> String {
        let s = (m.subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? String(localized: "(no subject)") : String(s.prefix(250))
    }

    /// Who sent it, to whom, when, the text, the attachments' names, and where it came from.
    public static func body(_ m: MailMessage, mailbox: String, max: Int = 60_000) -> String {
        var out = ""
        if let f = m.from, !f.isEmpty { out += "**From:** \(f)  \n" }
        if let t = m.to, !t.isEmpty { out += "**To:** \(t)  \n" }
        if let c = m.cc, !c.isEmpty { out += "**Cc:** \(c)  \n" }
        if let d = m.date, !d.isEmpty { out += "**Date:** \(d)  \n" }
        out += "**Subject:** \(title(m))\n\n"
        let text = (m.text ?? "").replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { out += String(localized: "(the message has no text)") }
        else if text.count > max { out += String(text.prefix(max)).trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + String(localized: "(cut here: the message goes on)") }
        else { out += text }
        let files = m.fileAttachments
        if !files.isEmpty { out += "\n\n" + String(localized: "Attachments: ") + files.map { $0.name ?? "attachment \($0.index)" }.joined(separator: ", ") }
        out += "\n\n---\n" + String(localized: "From mail: \(mailbox), message \(m.uid)")
        if let id = m.messageId, !id.isEmpty { out += ", Message-ID \(id)" }
        return out + "\n"
    }
}

// MARK: a message as a calendar entry

/// A new event's form as a message fills it: nothing is saved until the person presses Save.
public struct EventPrefill: Sendable, Hashable {
    public var title: String
    public var notes: String?
    /// nil: the next whole hour.
    public var start: Date?
    public var allDay: Bool
    public var location: String?
    /// The suggestion it came from, when the suite's calendar AI proposed it (saved with save-suggestion).
    public var suggestion: String?
    public init(title: String, notes: String? = nil, start: Date? = nil, allDay: Bool = false, location: String? = nil, suggestion: String? = nil) {
        self.title = title; self.notes = notes; self.start = start; self.allDay = allDay; self.location = location; self.suggestion = suggestion
    }
}

public enum MailToEvent {
    /// The subject without Re:/Fwd: in front.
    public static func eventTitle(_ subject: String?) -> String {
        var s = (subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let re = try! NSRegularExpression(pattern: "^(?:(?:re|fwd?|aw|wg|sv|tr)\\s*(?:\\[\\d+\\])?\\s*:\\s*)+", options: [.caseInsensitive])
        s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The notes of the entry: who sent it and the start of its own text.
    public static func notes(_ m: MailMessage, max: Int = 400) -> String {
        let own = DateGuess.ownText(m.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = own.count > max ? String(own.prefix(max)) + "…" : own
        return [m.from.map { String(localized: "From: \($0)") }, excerpt.isEmpty ? nil : excerpt].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// The suggestion for this message: by its Message-ID (hearthd 0.122.0), else by its folder and uid.
    public static func match(messageId: String?, mailbox: String, uid: Int64, in items: [CalSuggestion]) -> CalSuggestion? {
        func norm(_ s: String?) -> String? {
            guard let s else { return nil }
            let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t")).lowercased()
            return t.isEmpty ? nil : t
        }
        if let id = norm(messageId), let s = items.first(where: { norm($0.messageId) == id }) { return s }
        return items.first { $0.uid == uid && $0.mailbox == mailbox }
    }

    /// The suite's proposal as the form: its title, its when ("2026-01-24 19:00" or a day), its where.
    public static func fromSuggestion(_ s: CalSuggestion, message m: MailMessage?, calendar: Calendar = .current) -> EventPrefill {
        let w = (s.when ?? "").trimmingCharacters(in: .whitespaces)
        var start: Date?
        var allDay = false
        if w.count >= 10 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone
            if w.count > 10 { f.dateFormat = "yyyy-MM-dd HH:mm"; start = f.date(from: String(w.prefix(16))) }
            if start == nil { f.dateFormat = "yyyy-MM-dd"; start = f.date(from: String(w.prefix(10))); allDay = start != nil }
        }
        let title = (s.title ?? "").trimmingCharacters(in: .whitespaces)
        return EventPrefill(title: title.isEmpty ? eventTitle(s.subject) : title, notes: m.map { notes($0) }, start: start, allDay: allDay,
                            location: (s.where ?? "").isEmpty ? nil : s.where, suggestion: s.token)
    }

    /// Without AI: the subject, then the text, for a date and a time (`DateGuess`); nothing found: the next hour.
    public static func byRules(_ m: MailMessage, now: Date = Date(), calendar: Calendar = .current) -> EventPrefill {
        let inSubject = DateGuess.find(m.subject ?? "", now: now, calendar: calendar)
        let inText = DateGuess.find(DateGuess.ownText(m.text ?? ""), now: now, calendar: calendar)
        var found: DateGuess.Found?
        if let s = inSubject {
            if s.time == nil, let t = inText, t.day == s.day, t.time != nil { found = t } else { found = s }
        } else { found = inText }
        var start: Date?
        if let f = found { start = f.date(calendar) }
        return EventPrefill(title: eventTitle(m.subject), notes: notes(m), start: start, allDay: found != nil && found?.time == nil)
    }
}

/// A date and a time in plain words, found by rules (no AI): "tomorrow 3pm", "today at 10:30", "tonight", a weekday
/// ("Friday 2 pm", "next Tuesday"), "12/31" (month first) or "12/31/2026", "31 Dec 2026", "Dec 31", "December 31, 2026",
/// "2026-12-31", with a time near it ("3pm", "3:30 p.m.", "15:00", "noon"). The first date in the text wins; a time alone
/// is today's (tomorrow's once past). The Android app's rules, the same tests.
public enum DateGuess {
    public struct Day: Hashable, Sendable { public var year: Int; public var month: Int; public var day: Int }
    public struct Time: Hashable, Sendable { public var hour: Int; public var minute: Int }
    public struct Found: Hashable, Sendable {
        public var day: Day
        public var time: Time?
        public func date(_ cal: Calendar = .current) -> Date? {
            cal.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: time?.hour ?? 0, minute: time?.minute ?? 0))
        }
    }

    static let mon = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\\.?"
    static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static let days = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    static let iso = rx("\\b(\\d{4})-(\\d{2})-(\\d{2})\\b")
    static let numeric = rx("(?<![\\d/])(\\d{1,2})/(\\d{1,2})(?:/(\\d{4}|\\d{2}))?(?![\\d/])")
    static let dayMonth = rx("\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?\(mon)(?:,?\\s+(\\d{4}))?\\b")
    static let monthDay = rx("\\b\(mon)\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b(?:,?\\s+(\\d{4})\\b)?")
    static let relative = rx("\\b(today|tonight|tomorrow)\\b")
    static let weekday = rx("\\b(?:(next|this|on)\\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?\\b")
    static let ampm = rx("\\b(\\d{1,2})(?:[:.](\\d{2}))?\\s*([ap])\\.?\\s?m\\b\\.?")
    static let clock24 = rx("(?<![\\d:/.-])([01]?\\d|2[0-3]):([0-5]\\d)(?![\\d:])")
    static let noon = rx("\\b(noon|midday)\\b")

    struct Hit { var start: Int; var end: Int; var day: Day; var defaultTime: Time? }

    /// The text of the message itself: quoted lines (">") and the "On ... wrote:" line of a reply left out.
    public static func ownText(_ text: String, max: Int = 4000) -> String {
        let wrote = rx("^\\s*On .+ wrote:\\s*$")
        var out: [String] = []
        for l in text.components(separatedBy: "\n") {
            let ns = l as NSString
            if wrote.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) != nil { break }
            if l.trimmingCharacters(in: .whitespaces).hasPrefix("---------- Forwarded message") { break }
            if l.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix(">") { continue }
            out.append(l)
        }
        return String(out.joined(separator: "\n").prefix(max))
    }

    public static func find(_ text: String, now: Date = Date(), calendar cal: Calendar = .current) -> Found? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        func g(_ m: NSTextCheckingResult, _ i: Int) -> String { let r = m.range(at: i); return r.location == NSNotFound ? "" : ns.substring(with: r) }
        let today = cal.startOfDay(for: now)
        let tc = cal.dateComponents([.year, .month, .day], from: today)
        let todayDay = Day(year: tc.year!, month: tc.month!, day: tc.day!)
        func dayOf(_ d: Date) -> Day { let c = cal.dateComponents([.year, .month, .day], from: d); return Day(year: c.year!, month: c.month!, day: c.day!) }
        func valid(_ y: Int, _ m: Int, _ d: Int) -> Day? {
            guard (1...12).contains(m), (1...31).contains(d), let date = cal.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
            let c = cal.dateComponents([.year, .month, .day], from: date)
            return c.month == m && c.day == d ? Day(year: y, month: m, day: d) : nil
        }
        /// a date without a year: this year's, or next year's once it is more than two months gone
        func withYear(_ m: Int, _ d: Int, _ y: Int?) -> Day? {
            if let y { return valid(y, m, d) }
            guard let v = valid(todayDay.year, m, d), let date = cal.date(from: DateComponents(year: v.year, month: v.month, day: v.day)),
                  let limit = cal.date(byAdding: .month, value: -2, to: today) else { return nil }
            return date < limit ? valid(todayDay.year + 1, m, d) : v
        }
        func monthOf(_ w: String) -> Int? { months.firstIndex(of: String(w.lowercased().prefix(3))).map { $0 + 1 } }

        var hits: [Hit] = []
        for m in iso.matches(in: text, range: all) {
            if let d = valid(Int(g(m, 1))!, Int(g(m, 2))!, Int(g(m, 3))!) { hits.append(Hit(start: m.range.location, end: NSMaxRange(m.range) - 1, day: d)) }
        }
        for m in numeric.matches(in: text, range: all) {
            let y = Int(g(m, 3)).map { $0 < 100 ? 2000 + $0 : $0 }
            if let d = withYear(Int(g(m, 1))!, Int(g(m, 2))!, y) { hits.append(Hit(start: m.range.location, end: NSMaxRange(m.range) - 1, day: d)) }
        }
        for m in dayMonth.matches(in: text, range: all) {
            if let mo = monthOf(g(m, 2)), let d = withYear(mo, Int(g(m, 1))!, Int(g(m, 3))) { hits.append(Hit(start: m.range.location, end: NSMaxRange(m.range) - 1, day: d)) }
        }
        for m in monthDay.matches(in: text, range: all) {
            if let mo = monthOf(g(m, 1)), let d = withYear(mo, Int(g(m, 2))!, Int(g(m, 3))) { hits.append(Hit(start: m.range.location, end: NSMaxRange(m.range) - 1, day: d)) }
        }
        for m in relative.matches(in: text, range: all) {
            let s = m.range.location, e = NSMaxRange(m.range) - 1
            switch g(m, 1).lowercased() {
            case "today": hits.append(Hit(start: s, end: e, day: todayDay))
            case "tonight": hits.append(Hit(start: s, end: e, day: todayDay, defaultTime: Time(hour: 19, minute: 0)))
            default: hits.append(Hit(start: s, end: e, day: dayOf(cal.date(byAdding: .day, value: 1, to: today)!)))
            }
        }
        for m in weekday.matches(in: text, range: all) {
            guard let idx = days.firstIndex(of: g(m, 2).lowercased()) else { continue }
            // Calendar's weekday: 1 Sunday ... 7 Saturday; days[] starts on Monday
            let want = idx == 6 ? 1 : idx + 2
            let have = cal.component(.weekday, from: today)
            var ahead = (want - have + 7) % 7
            if g(m, 1).lowercased() == "next" && ahead == 0 { ahead = 7 }
            hits.append(Hit(start: m.range.location, end: NSMaxRange(m.range) - 1, day: dayOf(cal.date(byAdding: .day, value: ahead, to: today)!)))
        }

        var times: [(Int, Int, Time)] = []
        for m in ampm.matches(in: text, range: all) {
            var h = Int(g(m, 1))!
            let mi = Int(g(m, 2)) ?? 0
            guard (1...12).contains(h), mi <= 59 else { continue }
            let pm = g(m, 3).lowercased() == "p"
            if pm && h != 12 { h += 12 }
            if !pm && h == 12 { h = 0 }
            times.append((m.range.location, NSMaxRange(m.range) - 1, Time(hour: h, minute: mi)))
        }
        for m in clock24.matches(in: text, range: all) where !times.contains(where: { $0.0 <= m.range.location && m.range.location <= $0.1 }) {
            times.append((m.range.location, NSMaxRange(m.range) - 1, Time(hour: Int(g(m, 1))!, minute: Int(g(m, 2))!)))
        }
        for m in noon.matches(in: text, range: all) { times.append((m.range.location, NSMaxRange(m.range) - 1, Time(hour: 12, minute: 0))) }

        guard let first = hits.min(by: { $0.start < $1.start }) else {
            // a time alone: today's, tomorrow's once it has passed
            guard let t = times.min(by: { $0.0 < $1.0 })?.2 else { return nil }
            let nc = cal.dateComponents([.hour, .minute], from: now)
            let later = (t.hour, t.minute) > (nc.hour!, nc.minute!)
            return Found(day: later ? todayDay : dayOf(cal.date(byAdding: .day, value: 1, to: today)!), time: t)
        }
        // a time near the date (just after it, or a little before: "3pm on Friday")
        let near = times.filter { (s, e, _) in (s >= first.end - 1 && s - first.end <= 40) || (e <= first.start && first.start - e <= 25) }
            .min { abs($0.0 - first.end) < abs($1.0 - first.end) }
        return Found(day: first.day, time: near?.2 ?? first.defaultTime)
    }
}

// MARK: HTML mail

/// A message's HTML made ready for a sandboxed web view (`docs/api.md` "mail-read": the part as it came, nothing
/// cleaned): scripts, forms, frames and objects out, tracking pixels dropped, `cid:` images through the app's own scheme,
/// remote content blocked by a Content-Security-Policy until the person loads it, links left for the app to handle,
/// sized to the width, and dark when the device is dark and the mail sets no colours of its own.
public enum HTMLMail {
    /// The scheme the web view asks the app for an inline image by its Content-ID.
    public static let cidScheme = "hearth-cid"

    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive, .dotMatchesLineSeparators]) }
    static func replace(_ s: String, _ re: NSRegularExpression, _ t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }

    static let scripts = rx("<script\\b.*?</script\\s*>|<script\\b[^>]*/?>")
    static let dangerous = rx("<(iframe|frame|frameset|object|embed|applet|form|base|link|meta)\\b[^>]*>(?:.*?</\\1\\s*>)?")
    static let eventAttrs = rx("\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)")
    static let jsURL = rx("(href|src)\\s*=\\s*([\"']?)\\s*javascript:[^\"'>\\s]*\\2")
    static let imgTag = rx("<img\\b[^>]*>")
    static let remoteRef = rx("(?:src|background|poster)\\s*=\\s*[\"']?\\s*(?:https?:)?//|url\\(\\s*[\"']?\\s*(?:https?:)?//")
    static let cid = rx("([\"'(=]\\s*)cid:")
    static let colours = rx("bgcolor\\s*=|background(?:-color)?\\s*:|[^-]color\\s*:|<font\\b[^>]*color\\s*=")

    /// Whether the mail asks for anything from the internet (images, styles): the "Load images" bar shows then.
    public static func hasRemoteContent(_ html: String) -> Bool {
        remoteRef.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) != nil
    }

    /// Whether the mail paints its own colours (then it keeps them, on a light page, in dark mode too).
    public static func hasOwnColours(_ html: String) -> Bool {
        colours.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) != nil
    }

    /// An image of one pixel (or none), or one hidden: a tracking pixel.
    public static func isTrackingPixel(_ tag: String) -> Bool {
        let t = tag.lowercased()
        func attr(_ n: String) -> Int? {
            let re = rx("\\b\(n)\\s*=\\s*[\"']?\\s*(\\d+)")
            let ns = t as NSString
            guard let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return Int(ns.substring(with: m.range(at: 1)))
        }
        func style(_ n: String) -> Int? {
            let re = rx("[;\"'\\s]\(n)\\s*:\\s*(\\d+)(?:px)?\\s*[;\"']")
            let ns = t as NSString
            guard let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return Int(ns.substring(with: m.range(at: 1)))
        }
        let w = attr("width") ?? style("width"), h = attr("height") ?? style("height")
        if let w, let h, w <= 1, h <= 1 { return true }
        if (w == 0) || (h == 0) { return true }
        if t.contains("display:none") || t.contains("display: none") || t.contains("visibility:hidden") || t.contains("visibility: hidden") { return true }
        return false
    }

    /// The HTML cleaned for the web view (see the type's note).
    public static func sanitized(_ html: String) -> String {
        var s = replace(html, scripts, "")
        s = replace(s, dangerous, "")
        s = replace(s, eventAttrs, "")
        s = replace(s, jsURL, "$1=\"#\"")
        // tracking pixels out
        let ns = s as NSString
        var out = ""
        var at = 0
        for m in imgTag.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            let tag = ns.substring(with: m.range)
            if !isTrackingPixel(tag) { out += tag }
            at = NSMaxRange(m.range)
        }
        out += ns.substring(from: at)
        // cid: images through the app's scheme
        return replace(out, cid, "$1\(cidScheme):")
    }

    /// The document the web view loads: the policy first (remote content only when `allowRemote`), the width and the
    /// look, then the mail.
    public static func document(_ html: String, allowRemote: Bool, dark: Bool) -> String {
        let img = allowRemote ? "img-src * data: \(cidScheme):; media-src * data:; font-src * data:; style-src * 'unsafe-inline'"
                              : "img-src data: \(cidScheme):; media-src data:; font-src data:; style-src 'unsafe-inline'"
        let csp = "default-src 'none'; script-src 'none'; \(img)"
        let ownColours = hasOwnColours(html)
        let darkCSS = dark && !ownColours
            ? "html,body{background:transparent;color:#E8E8E8}a{color:#8AB4F8}blockquote{border-left:3px solid #555;margin-left:0;padding-left:10px;color:#BBB}"
            : "html{background:#FFFFFF}body{color:#1C1C1E}"
        let head = """
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="\(dark && !ownColours ? "dark" : "light")">
        <style>html{-webkit-text-size-adjust:100%}body{margin:0;padding:8px 2px;font:-apple-system-body;word-wrap:break-word;overflow-wrap:anywhere}\
        img{max-width:100%!important;height:auto!important}table{max-width:100%!important}pre{white-space:pre-wrap}\(darkCSS)</style>
        """
        return head + sanitized(html)
    }

    /// The Content-ID a `hearth-cid:` address names.
    public static func contentId(of url: URL) -> String? {
        guard url.scheme?.lowercased() == cidScheme else { return nil }
        let s = url.absoluteString.dropFirst(cidScheme.count + 1)
        let id = String(s).removingPercentEncoding ?? String(s)
        return id.isEmpty ? nil : id
    }

    /// The attachment a Content-ID names (case and brackets aside).
    public static func attachment(for contentId: String, in atts: [MailAttachment]) -> MailAttachment? {
        let want = contentId.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")).lowercased()
        return atts.first { ($0.contentId ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "<> ")).lowercased() == want }
    }

    /// The sender's address, lower case (the "always from this sender" list keys on it).
    public static func senderKey(_ m: MailMessage) -> String? {
        let a = (m.fromAddress ?? m.from ?? "").lowercased()
        if let lt = a.firstIndex(of: "<"), let gt = a.lastIndex(of: ">"), lt < gt { return String(a[a.index(after: lt)..<gt]).trimmingCharacters(in: .whitespaces) }
        let t = a.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }
}
