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

    public init(calendar: String, file: String, title: String?, start: String, end: String?, allDay: Bool = false,
                recurring: Bool = false, recurrenceId: String? = nil, location: String? = nil, color: String? = nil) {
        self.calendar = calendar; self.file = file; self.title = title; self.start = start; self.end = end
        self.allDay = allDay; self.recurring = recurring; self.recurrenceId = recurrenceId; self.location = location; self.color = color
        self.changed = false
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
    public var id: String { token }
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
    public init() {}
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
}

extension SuiteAPI {
    public func calendars() async throws -> CalendarList { try await client.get("/api/v1/calendar/calendars") }

    public func calendarCreate(name: String) async throws -> CalendarInfo {
        struct Body: Encodable { let name: String }
        return try await client.send("POST", "/api/v1/calendar/calendars", body: Body(name: name))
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
    public func dismissSuggestion(_ token: String) async throws {
        let _: JSONValue = try await client.send("POST", "/api/v1/calendar/suggestions/\(Self.seg(token))/dismiss")
    }
}
