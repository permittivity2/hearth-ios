import Foundation

// The calendar through the API (`docs/api.md`, "Calendar"; the suite's `docs/calendar.md`, "The JSON routes"): over
// CalDAV as the account on the suite's side. Times are ISO 8601 with the offset of the suite's zone; a whole-day event
// has dates, the end exclusive (one day on the 15th: start 2026-01-15, end 2026-01-16). An event is named by its
// calendar's slug and its file; one occurrence of a series by `recurrence_id` beside them.

public struct CalendarInfo: Codable, Sendable, Hashable, Identifiable {
    public var slug: String
    public var name: String?
    public var color: String?
    public var id: String { slug }
    public init(slug: String, name: String? = nil, color: String? = nil) { self.slug = slug; self.name = name; self.color = color }
    public var title: String { (name?.isEmpty == false ? name : nil) ?? slug }
}

public struct CalendarList: Codable, Sendable, Hashable {
    public var items: [CalendarInfo]
    public var total: Int?
    /// The suite's calendar zone (an event's times carry its offset).
    public var timezone: String?
    public init(items: [CalendarInfo], timezone: String? = nil) { self.items = items; self.total = items.count; self.timezone = timezone }
}

/// One event, or one occurrence of a series: a row of `calendar-events`, or the whole event of `calendar-event` (then
/// `repeat`, `rrule` and the stamps are there too).
public struct CalEvent: Codable, Sendable, Hashable, Identifiable {
    public var calendar: String
    public var calendarName: String?
    public var color: String?
    public var file: String
    public var uid: String?
    public var etag: String?
    public var title: String?
    public var location: String?
    public var description: String?
    public var start: String
    public var end: String?
    @LooseBool public var allDay: Bool
    @LooseBool public var recurring: Bool
    /// The key of this occurrence (its original start in the series' zone); nil for a single event and for the first
    /// occurrence of a series.
    public var recurrenceId: String?
    /// This occurrence was changed on its own.
    @LooseBool public var changed: Bool
    // the whole event
    public var `repeat`: String?
    public var rrule: String?
    public var changedOccurrences: Int?
    public var excludedOccurrences: Int?
    public var sequence: Int?
    public var created: String?
    public var lastModified: String?
    // guests and reminders (hearthd 0.120.0)
    public var alarms: [CalAlarm]?
    public var organizer: CalPerson?
    public var attendees: [CalAttendee]?
    @LooseBool public var isOrganizer: Bool
    /// The suite's key of this occurrence (every occurrence of a series, the first one too); what `recurrence_id` takes.
    public var occurrenceKey: String?
    /// What a save mailed the guests (the answer of calendar-add/update).
    public var invitations: InvitationsSent?

    public init(calendar: String, file: String, title: String?, start: String, end: String?, allDay: Bool = false,
                recurring: Bool = false, recurrenceId: String? = nil, location: String? = nil, color: String? = nil) {
        self.calendar = calendar; self.file = file; self.title = title; self.start = start; self.end = end
        self.allDay = allDay; self.recurring = recurring; self.recurrenceId = recurrenceId; self.location = location; self.color = color
        self.changed = false
        self.isOrganizer = false
    }

    /// One row per occurrence: the calendar, the file and the occurrence.
    public var id: String { "\(calendar)/\(file)#\(recurrenceId ?? "")" }

    public var startDate: Date? { CalTime.parse(start, allDay: allDay) }
    /// The end, exclusive; an event without one lasts an hour (a whole day: one day).
    public var endDate: Date? {
        if let e = end.flatMap({ CalTime.parse($0, allDay: allDay) }) { return e }
        guard let s = startDate else { return nil }
        return allDay ? Calendar.current.date(byAdding: .day, value: 1, to: s) : s.addingTimeInterval(3600)
    }

    public var shownTitle: String { (title?.isEmpty == false ? title : nil) ?? String(localized: "(no title)") }

    /// Whether the event covers some of the local day that starts at `day` (midnight).
    public func touches(day: Date, calendar cal: Calendar = .current) -> Bool {
        guard let s = startDate, let e = endDate else { return false }
        let dayStart = cal.startOfDay(for: day)
        guard let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { return false }
        let end = max(e, s.addingTimeInterval(allDay ? 0 : 1))
        return s < dayEnd && end > dayStart
    }

    /// The occurrence key to change or delete this one occurrence on its own: the row's own, else (the first occurrence
    /// of a series) its start written as the series' keys are -- in the suite's zone, `20260120T100000` or `20260120`.
    public func occurrenceKey(suiteZone: TimeZone?) -> String? {
        if let r = recurrenceId, !r.isEmpty { return r }
        if recurring, let k = occurrenceKey, !k.isEmpty { return k }
        guard recurring, let s = startDate else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = allDay ? .current : (suiteZone ?? .current)
        f.dateFormat = allDay ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss"
        return f.string(from: s)
    }
}

public struct CalEventList: Codable, Sendable, Equatable {
    public var items: [CalEvent]
    public var total: Int?
    public var from: String?
    public var to: String?
    public var timezone: String?
    public var errors: JSONValue?
    public init(items: [CalEvent], from: String? = nil, to: String? = nil, timezone: String? = nil) {
        self.items = items; self.from = from; self.to = to; self.timezone = timezone
    }
}

/// A reminder: minutes before the start (negative: after) and how -- display (a notification) or email. One set at a
/// fixed time or before the end comes with `minutesBefore` nil and its `trigger`, and goes back as it came.
public struct CalAlarm: Codable, Sendable, Hashable, Identifiable {
    public var minutesBefore: Int?
    public var action: String?
    public var trigger: String?
    public var related: String?
    public init(minutesBefore: Int?, action: String = "display") { self.minutesBefore = minutesBefore; self.action = action }
    public var id: String { "\(minutesBefore.map(String.init) ?? trigger ?? "?")|\(action ?? "")" }
    public var isEmail: Bool { action == "email" }

    /// "15 minutes before", "1 hour before", "at the start", "1 day before", "set elsewhere".
    public var words: String {
        guard let m = minutesBefore else { return String(localized: "at a time set elsewhere") }
        let how = isEmail ? String(localized: "by email") : String(localized: "notification")
        return "\(Self.lead(m)) · \(how)"
    }

    public static func lead(_ m: Int) -> String {
        if m == 0 { return String(localized: "at the start") }
        let a = abs(m)
        let span: String
        if a % 10080 == 0 { span = a == 10080 ? String(localized: "1 week") : String(localized: "\(a / 10080) weeks") }
        else if a % 1440 == 0 { span = a == 1440 ? String(localized: "1 day") : String(localized: "\(a / 1440) days") }
        else if a % 60 == 0 { span = a == 60 ? String(localized: "1 hour") : String(localized: "\(a / 60) hours") }
        else { span = a == 1 ? String(localized: "1 minute") : String(localized: "\(a) minutes") }
        return m > 0 ? String(localized: "\(span) before") : String(localized: "\(span) after the start")
    }

    /// The choices of the editor's menu.
    public static let choices = [0, 5, 10, 15, 30, 60, 120, 1440, 2880, 10080]
}

public struct CalPerson: Codable, Sendable, Hashable {
    public var email: String?
    public var name: String?
    public init(email: String?, name: String? = nil) { self.email = email; self.name = name }
    public var shown: String { (name?.isEmpty == false ? name : nil) ?? email ?? "" }
}

/// A guest: the address, the name, whether they must come (required) or may (optional), and their answer.
public struct CalAttendee: Codable, Sendable, Hashable, Identifiable {
    public var email: String
    public var name: String?
    /// required or optional.
    public var role: String?
    /// needs-action, accepted, declined, tentative.
    public var rsvpStatus: String?
    public var id: String { email.lowercased() }
    public init(email: String, name: String? = nil, role: String = "required", rsvpStatus: String? = nil) {
        self.email = email; self.name = name; self.role = role; self.rsvpStatus = rsvpStatus
    }
    public var isOptional: Bool { role == "optional" }
    public var answerWords: String { CalAttendee.words(rsvpStatus) }

    public static func words(_ status: String?) -> String {
        switch status {
        case "accepted": String(localized: "Going")
        case "declined": String(localized: "Not going")
        case "tentative": String(localized: "Maybe")
        default: String(localized: "No answer yet")
        }
    }
    public static func icon(_ status: String?) -> String {
        switch status {
        case "accepted": "checkmark.circle.fill"
        case "declined": "xmark.circle.fill"
        case "tentative": "questionmark.circle.fill"
        default: "circle.dotted"
        }
    }
}

/// What a save mailed: `sent` (new guests), `updated`, `cancelled` -- each a number or a list -- and an error line.
public struct InvitationsSent: Codable, Sendable, Hashable {
    public var sent: JSONValue?
    public var updated: JSONValue?
    public var cancelled: JSONValue?
    public var error: String?
    public static func count(_ v: JSONValue?) -> Int {
        switch v { case .number(let n): Int(n); case .array(let a): a.count; default: 0 }
    }
    public var sentCount: Int { Self.count(sent) }
    public var updatedCount: Int { Self.count(updated) }
    public var cancelledCount: Int { Self.count(cancelled) }
    /// "Invitation mailed to 2 guests; 1 told of the change." -- nil when nothing was mailed.
    public var words: String? {
        var parts: [String] = []
        if sentCount > 0 { parts.append(sentCount == 1 ? String(localized: "Invitation mailed to 1 guest") : String(localized: "Invitation mailed to \(sentCount) guests")) }
        if updatedCount > 0 { parts.append(updatedCount == 1 ? String(localized: "1 guest told of the change") : String(localized: "\(updatedCount) guests told of the change")) }
        if cancelledCount > 0 { parts.append(cancelledCount == 1 ? String(localized: "1 guest told it is off") : String(localized: "\(cancelledCount) guests told it is off")) }
        if let e = error, !e.isEmpty { parts.append(String(localized: "the mail server said: \(e)")) }
        return parts.isEmpty ? nil : parts.joined(separator: "; ") + "."
    }
}

public struct InviteResendResult: Codable, Sendable, Hashable {
    public var ok: LooseBool?
    public var invitations: InvitationsSent?
}

/// An invitation to the account from someone of the suite (`calendar-invitations`).
public struct CalInvitation: Codable, Sendable, Hashable, Identifiable {
    public var invitationId: Int64
    /// new, accepted, tentative, declined, cancelled.
    public var state: String?
    public var rsvpStatus: String?
    public var uid: String?
    public var address: String?
    public var organizer: CalPerson?
    public var title: String?
    public var location: String?
    public var description: String?
    public var start: String?
    public var end: String?
    @LooseBool public var allDay: Bool
    @LooseBool public var recurring: Bool
    public var attendees: [CalAttendee]?
    public var calendar: String?
    public var file: String?
    public var receivedAt: String?
    public var answeredAt: String?
    public var organizerTold: LooseBool?
    public var id: Int64 { invitationId }
    public init(invitationId: Int64, title: String?, start: String?, state: String = "new") {
        self.invitationId = invitationId; self.title = title; self.start = start; self.state = state
        self.allDay = false; self.recurring = false
    }

    /// The event as sent, for the shared views (times, title).
    public var asEvent: CalEvent {
        var e = CalEvent(calendar: calendar ?? "", file: file ?? "", title: title, start: start ?? "", end: end, allDay: allDay, recurring: recurring, location: location)
        e.description = description; e.organizer = organizer; e.attendees = attendees
        return e
    }
    public var stateWords: String {
        switch state {
        case "accepted": String(localized: "You said yes")
        case "tentative": String(localized: "You said maybe")
        case "declined": String(localized: "You said no")
        case "cancelled": String(localized: "Cancelled by the organizer")
        default: String(localized: "Waiting for your answer")
        }
    }
}

public struct CalInvitationList: Codable, Sendable, Hashable {
    public var items: [CalInvitation]
    public var total: Int?
    public var waiting: Int?
}

public struct CalendarSettings: Codable, Sendable, Hashable {
    public var timezone: String?
    public var weekStart: String?
    @LooseBool public var ai: Bool
}

public struct CalSuggestion: Codable, Sendable, Hashable, Identifiable {
    public var token: String
    public var title: String?
    public var when: String?
    public var `where`: String?
    public var kind: String?
    public var why: String?
    public var sender: String?
    public var subject: String?
    /// The mail it came from (hearthd 0.122.0): its Message-ID as mail-read answers it, and where the API found it.
    public var messageId: String?
    public var mailbox: String?
    public var uid: Int64?
    /// False when the AI found no date (save-suggestion then needs a start).
    public var dated: LooseBool?
    public var id: String { token }
    public init(token: String, title: String? = nil, when: String? = nil, where place: String? = nil, subject: String? = nil, sender: String? = nil, messageId: String? = nil, mailbox: String? = nil, uid: Int64? = nil) {
        self.token = token; self.title = title; self.when = when; self.where = place; self.subject = subject; self.sender = sender
        self.messageId = messageId; self.mailbox = mailbox; self.uid = uid
    }
}
struct CalSuggestionList: Codable, Sendable { var items: [CalSuggestion] }

/// The fields of a new event, or the changed fields of a PATCH (nil: not sent, the suite keeps it). `start`/`end` are
/// ISO 8601 with an offset (or dates for a whole day: the end exclusive). `repeat`: none, daily, weekly, monthly, yearly.
public struct CalEventInput: Codable, Sendable, Hashable {
    public var calendar: String?
    public var title: String?
    public var start: String?
    public var end: String?
    public var allDay: Bool?
    public var location: String?
    public var description: String?
    public var `repeat`: String?
    public var etag: String?
    /// The reminders, all of them ([] removes them).
    public var alarms: [CalAlarm]?
    /// The guests, all of them: saving mails the invitation (or the update, or the cancellation).
    public var attendees: [CalAttendee]?
    /// false: mail nobody.
    public var notify: Bool?
    /// Move the event (the whole series) to another calendar.
    public var toCalendar: String?
    public init() {}
}

/// Local reminders for the "display" alarms: the times to post a notification for the events coming up.
public enum AlarmPlan {
    public struct Fire: Sendable, Hashable {
        public var id: String
        public var at: Date
        public var title: String
        public var body: String
    }

    /// The display alarms of `events` that fire after `now` and before `now + horizon`, soonest first, `limit` at most
    /// (iOS keeps 64 waiting notifications per app). The id names the event, the occurrence and the alarm, so the
    /// same plan twice replaces rather than doubles.
    public static func fires(_ events: [CalEvent], now: Date, horizon: TimeInterval = 14 * 86400, limit: Int = 48, account: String = "") -> [Fire] {
        var out: [Fire] = []
        for e in events {
            guard let start = e.startDate else { continue }
            for a in e.alarms ?? [] where !a.isEmail {
                guard let m = a.minutesBefore else { continue }
                let at = start.addingTimeInterval(TimeInterval(-m * 60))
                guard at > now, at < now.addingTimeInterval(horizon) else { continue }
                let when = m == 0 ? String(localized: "Now") : CalAlarm.lead(m).capitalizedFirst
                out.append(Fire(id: "alarm|\(account)|\(e.calendar)/\(e.file)#\(e.recurrenceId ?? e.occurrenceKey ?? "")|\(m)",
                                at: at, title: e.shownTitle,
                                body: [when, e.location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")))
            }
        }
        var seen = Set<String>()
        return out.sorted { $0.at < $1.at }.filter { seen.insert($0.id).inserted }.prefix(limit).map { $0 }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Reading and writing the API's times. A time with an offset is an instant (shown in the device's zone); a date
/// alone is a whole day, read as that day on the device's calendar.
public enum CalTime {
    static func iso() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }
    static func dayFormatter(_ zone: TimeZone = .current) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    public static func parse(_ s: String, allDay: Bool = false, zone: TimeZone? = nil) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count == 10 { return dayFormatter().date(from: t) }   // a date: that day here
        if allDay, t.count >= 10 { return dayFormatter().date(from: String(t.prefix(10))) }
        if let d = iso().date(from: t) { return d }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: t) { return d }
        // a date-time with no offset: the suite's zone (as the API reads it)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone ?? .current
        for p in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] { f.dateFormat = p; if let d = f.date(from: t) { return d } }
        return nil
    }

    /// An instant as the API takes it: the device's zone's offset spelled out (`2026-01-20T16:00:00+01:00`).
    public static func dateTime(_ d: Date, zone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = zone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// A day as the API takes it (`2026-01-20`), the device's day.
    public static func day(_ d: Date) -> String { dayFormatter().string(from: d) }
}

/// The columns of a day's timed events: events that overlap sit side by side, each in the first free column; `of` is
/// how many columns its group of overlapping events needs.
public enum DayLayout {
    public struct Slot: Sendable, Hashable { public var column: Int; public var of: Int }

    public static func columns(_ spans: [(start: Date, end: Date)]) -> [Slot] {
        let order = spans.indices.sorted { (spans[$0].start, spans[$0].end) < (spans[$1].start, spans[$1].end) }
        var slot = [Slot](repeating: Slot(column: 0, of: 1), count: spans.count)
        var group: [Int] = []
        var columnsEnd: [Date] = []
        var groupEnd = Date.distantPast
        func closeGroup() {
            for i in group { slot[i].of = max(columnsEnd.count, 1) }
            group = []; columnsEnd = []
        }
        for i in order {
            let s = spans[i].start
            let e = max(spans[i].end, s.addingTimeInterval(15 * 60))
            if !group.isEmpty && s >= groupEnd { closeGroup() }
            if let free = columnsEnd.firstIndex(where: { $0 <= s }) {
                columnsEnd[free] = e; slot[i].column = free
            } else {
                columnsEnd.append(e); slot[i].column = columnsEnd.count - 1
            }
            group.append(i)
            groupEnd = max(groupEnd, e)
        }
        closeGroup()
        return slot
    }
}

extension AbilityIndex {
    /// The calendar: the calendars and the events of a range (`calendars`, `calendar-events`; since hearthd 0.97.0).
    public var hasCalendar: Bool { hasAll("calendars", "calendar-events") }
    public var canEditCalendar: Bool { hasAll("calendar-add", "calendar-update", "calendar-delete") }
    public var hasCalendarSuggestions: Bool { hasAll("calendar-suggestions", "save-suggestion", "dismiss-suggestion") }
    public var hasInvitations: Bool { hasAll("calendar-invitations", "calendar-invitation-answer") }
    public var canChangeCalendars: Bool { hasAll("calendar-change", "calendar-remove") }
    /// Guests and reminders on events (the event abilities take `attendees` and `alarms`).
    public var hasGuests: Bool { self["calendar-add"]?.takes("attendees") ?? false }
}

extension SuiteAPI {
    public func calendars() async throws -> CalendarList { try await client.get("/api/v1/calendar/calendars") }

    public func calendarCreate(name: String, color: String? = nil) async throws -> CalendarInfo {
        struct Body: Encodable { let name: String; let color: String? }
        return try await client.send("POST", "/api/v1/calendar/calendars", body: Body(name: name, color: color))
    }

    /// calendar-change: a new name or colour (the slug stays).
    public func calendarChange(slug: String, name: String?, color: String?) async throws -> CalendarInfo {
        struct Body: Encodable { let name: String?; let color: String? }
        return try await client.send("PATCH", "/api/v1/calendar/calendars/\(Self.seg(slug))", body: Body(name: name, color: color))
    }

    /// calendar-remove: the calendar and its events, for good (never the only one: 409).
    public func calendarRemove(slug: String) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/calendar/calendars/\(Self.seg(slug))", query: [URLQueryItem(name: "confirm", value: "true")])
    }

    public func calendarInvitations(all: Bool = false) async throws -> CalInvitationList {
        try await client.get("/api/v1/calendar/invitations", query: all ? [URLQueryItem(name: "all", value: "true")] : [])
    }

    /// calendar-invitation-answer: accepted, tentative or declined.
    public func calendarInvitationAnswer(id: Int64, answer: String, calendar: String? = nil) async throws -> CalInvitation {
        struct Body: Encodable { let answer: String; let calendar: String? }
        return try await client.send("POST", "/api/v1/calendar/invitations/\(id)/answer", body: Body(answer: answer, calendar: calendar))
    }

    /// calendar-invite-resend: to every guest, or to the ones named; `{ok, invitations}`.
    public func calendarInviteResend(calendar: String, file: String, to: [String]? = nil) async throws -> InviteResendResult {
        struct Body: Encodable { let to: [String]? }
        return try await client.send("POST", Self.eventPath(calendar, file) + "/invite", body: Body(to: to))
    }

    /// calendar-events: every occurrence touching the days from..to (both included; 400 days at most), one row each.
    public func calendarEvents(from: String, to: String, calendar: String? = nil) async throws -> CalEventList {
        var q = [URLQueryItem(name: "from", value: from), URLQueryItem(name: "to", value: to)]
        if let calendar { q.append(URLQueryItem(name: "calendar", value: calendar)) }
        return try await client.get("/api/v1/calendar/events", query: q)
    }

    static func eventPath(_ calendar: String, _ file: String) -> String { "/api/v1/calendar/events/\(seg(calendar))/\(seg(file))" }
    static func occurrence(_ key: String?) -> [URLQueryItem] { key.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "recurrence_id", value: $0)] } ?? [] }

    /// calendar-event: the event (a series' own fields), or one occurrence of it with `recurrenceId`.
    public func calendarEvent(calendar: String, file: String, recurrenceId: String? = nil) async throws -> CalEvent {
        try await client.get(Self.eventPath(calendar, file), query: Self.occurrence(recurrenceId))
    }

    public func calendarAdd(_ input: CalEventInput) async throws -> CalEvent {
        try await client.send("POST", "/api/v1/calendar/events", body: input)
    }

    /// calendar-update: with `recurrenceId` that occurrence alone changes, else the event (the whole series).
    public func calendarUpdate(calendar: String, file: String, recurrenceId: String? = nil, _ input: CalEventInput) async throws -> CalEvent {
        try await client.send("PATCH", Self.eventPath(calendar, file), query: Self.occurrence(recurrenceId), body: input)
    }

    /// calendar-delete: the event (a whole series), or with `recurrenceId` that one occurrence.
    public func calendarDelete(calendar: String, file: String, recurrenceId: String? = nil, etag: String? = nil) async throws {
        var q = Self.occurrence(recurrenceId)
        if let etag, !etag.isEmpty { q.append(URLQueryItem(name: "etag", value: etag)) }
        let _: JSONValue = try await client.send("DELETE", Self.eventPath(calendar, file), query: q)
    }

    public func calendarSettings() async throws -> CalendarSettings { try await client.get("/api/v1/calendar/settings") }

    public func calendarSuggestions() async throws -> [CalSuggestion] {
        try await client.get("/api/v1/calendar/suggestions", as: CalSuggestionList.self).items
    }
    public func saveSuggestion(_ token: String) async throws -> CalEvent {
        try await client.send("POST", "/api/v1/calendar/suggestions/\(Self.seg(token))/save")
    }
    /// save-suggestion with the fields the person changed (hearthd 0.122.0: "Edit calendar entry").
    public func saveSuggestion(_ token: String, edits: SuggestionEdits) async throws {
        let _: JSONValue = try await client.send("POST", "/api/v1/calendar/suggestions/\(Self.seg(token))/save", body: edits)
    }
    public func dismissSuggestion(_ token: String) async throws {
        let _: JSONValue = try await client.send("POST", "/api/v1/calendar/suggestions/\(Self.seg(token))/dismiss")
    }
}
