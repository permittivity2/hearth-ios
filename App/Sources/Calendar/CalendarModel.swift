import SwiftUI
import HearthAPI
import HearthCache

/// The calendar's state for one account: its calendars (each on or off on this device), the suite's zone and week
/// start, and the events of the ranges looked at -- each range from the device's copy first, then the suite's answer.
@MainActor
@Observable
final class CalendarModel {
    enum Mode: String, CaseIterable, Identifiable {
        case month, week, day, agenda
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self { case .month: "Month"; case .week: "Week"; case .day: "Day"; case .agenda: "Agenda" }
        }
    }

    var mode: Mode = .month
    /// The day the views are about (the month, week or day holding it; the agenda starts at today).
    var selected = Calendar.current.startOfDay(for: Date())
    var calendars: [CalendarInfo] = []
    var calendarsLoaded = false
    var hidden: Set<String> = []
    var suiteZone: TimeZone?
    var weekStartsSunday: Bool?
    var rows: [String: [CalEvent]] = [:]
    var updated: Date?
    var error: String?
    var loading = false
    /// Bumped by a write, so the ranges are asked again.
    var tick = 0
    /// What the last save mailed the guests, in words (shown over the calendar until the next change).
    var notice: String?
    /// An event the editor moved to another calendar (its page reads it there).
    var moved: EventRef?
    /// The invitations from people of the suite waiting for an answer.
    var invitationsWaiting = 0

    static let calendarsKey = "cal:calendars"
    static let hiddenKey = "cal:hidden"
    static let settingsKey = "cal:settings"
    static func rangeKey(_ from: String, _ to: String) -> String { "cal:events:\(from)_\(to)" }

    /// The device's calendar with the suite's week start (the suite keeps one for everyone).
    var cal: Calendar {
        var c = Calendar.current
        if let s = weekStartsSunday { c.firstWeekday = s ? 1 : 2 }
        return c
    }

    // MARK: ranges

    /// The days a mode shows around `selected`: [first, last] (both included).
    func range(_ mode: Mode? = nil) -> (Date, Date) {
        let c = cal
        switch mode ?? self.mode {
        case .month:
            let first = c.date(from: c.dateComponents([.year, .month], from: selected))!
            let lead = (c.component(.weekday, from: first) - c.firstWeekday + 7) % 7
            let start = c.date(byAdding: .day, value: -lead, to: first)!
            return (start, c.date(byAdding: .day, value: 41, to: start)!)
        case .week:
            let lead = (c.component(.weekday, from: selected) - c.firstWeekday + 7) % 7
            let start = c.date(byAdding: .day, value: -lead, to: selected)!
            return (start, c.date(byAdding: .day, value: 6, to: start)!)
        case .day:
            return (selected, selected)
        case .agenda:
            let today = c.startOfDay(for: Date())
            let start = min(today, selected)
            return (start, c.date(byAdding: .day, value: 59, to: start)!)
        }
    }

    func days(from: Date, to: Date) -> [Date] {
        var out: [Date] = []
        var d = from
        while d <= to { out.append(d); d = cal.date(byAdding: .day, value: 1, to: d)! }
        return out
    }

    /// The range asked of the suite: a day more on each side, as the suite counts its days in its own zone.
    private func asked(_ r: (Date, Date)) -> (String, String) {
        (CalTime.day(cal.date(byAdding: .day, value: -1, to: r.0)!), CalTime.day(cal.date(byAdding: .day, value: 1, to: r.1)!))
    }

    /// Where a mode's range is kept on the device (the demo seeds it).
    func cacheKey(_ mode: Mode? = nil) -> String { let (f, t) = asked(range(mode)); return Self.rangeKey(f, t) }

    /// The events of the shown range (the calendars switched off left out).
    func events(in r: (Date, Date)? = nil) -> [CalEvent] {
        let (f, t) = asked(r ?? range())
        return (rows[Self.rangeKey(f, t)] ?? []).filter { !hidden.contains($0.calendar) }
    }

    /// One day's events: whole days first, then by start.
    func events(on day: Date, from list: [CalEvent]) -> [CalEvent] {
        list.filter { $0.touches(day: day, calendar: cal) }.sorted { a, b in
            if a.allDay != b.allDay { return a.allDay }
            return (a.startDate ?? .distantPast, a.shownTitle) < (b.startDate ?? .distantPast, b.shownTitle)
        }
    }

    func color(of slug: String) -> Color {
        Color(hex: calendars.first { $0.slug == slug }?.color ?? "") ?? Theme.accent
    }

    // MARK: loading

    func loadCalendars(_ model: AppModel) async {
        let cache = model.cache
        if calendars.isEmpty, let c = cache.get(Self.calendarsKey, as: CalendarList.self) { apply(c.value); calendarsLoaded = true }
        if let h = cache.get(Self.hiddenKey, as: [String].self) { hidden = Set(h.value) }
        if weekStartsSunday == nil, let s = cache.get(Self.settingsKey, as: CalendarSettings.self) { weekStartsSunday = s.value.weekStart == "sunday" }
        guard let api = model.api else { return }
        do {
            let list = try await api.calendars()
            apply(list); calendarsLoaded = true
            cache.put(Self.calendarsKey, list)
        } catch { self.error = shownMessage(error) }
        if model.index.abilities.isEmpty || model.index.has("calendar-settings"), let s = try? await api.calendarSettings() {
            weekStartsSunday = s.weekStart == "sunday"
            if let z = s.timezone.flatMap(TimeZone.init(identifier:)) { suiteZone = z }
            cache.put(Self.settingsKey, s)
        }
    }

    private func apply(_ list: CalendarList) {
        calendars = list.items
        if let z = list.timezone.flatMap(TimeZone.init(identifier:)) { suiteZone = z }
    }

    func load(_ model: AppModel, mode: Mode? = nil) async {
        let (f, t) = asked(range(mode))
        let key = Self.rangeKey(f, t)
        if rows[key] == nil, let c = model.cache.get(key, as: [CalEvent].self) { rows[key] = c.value; updated = c.updated }
        guard let api = model.api else { return }
        loading = rows[key] == nil
        defer { loading = false }
        do {
            let answer = try await api.calendarEvents(from: f, to: t)
            rows[key] = answer.items
            if let z = answer.timezone.flatMap(TimeZone.init(identifier:)) { suiteZone = z }
            updated = Date(); error = nil
            model.cache.put(key, answer.items)
        } catch { self.error = shownMessage(error) }
    }

    func setHidden(_ slug: String, _ off: Bool, cache: Cache) {
        if off { hidden.insert(slug) } else { hidden.remove(slug) }
        cache.put(Self.hiddenKey, Array(hidden).sorted())
    }

    // MARK: moving

    func step(_ n: Int) {
        let c = cal
        switch mode {
        case .month: selected = c.date(byAdding: .month, value: n, to: selected)!
        case .week: selected = c.date(byAdding: .day, value: 7 * n, to: selected)!
        case .day: selected = c.date(byAdding: .day, value: n, to: selected)!
        case .agenda: selected = c.date(byAdding: .day, value: 30 * n, to: selected)!
        }
    }

    func today() { selected = cal.startOfDay(for: Date()) }

    var title: String {
        switch mode {
        case .month: return selected.formatted(.dateTime.month(.wide).year())
        case .week:
            let (a, b) = range(.week)
            return "\(a.formatted(.dateTime.month(.abbreviated).day())) – \(b.formatted(.dateTime.month(.abbreviated).day().year()))"
        case .day: return selected.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        case .agenda: return String(localized: "Agenda")
        }
    }
}

/// An event as the screens name it: its calendar and file, and the occurrence (nil: a single event, or the series).
struct EventRef: Hashable, Identifiable {
    var calendar: String
    var file: String
    var recurrenceId: String?
    var id: String { "\(calendar)/\(file)#\(recurrenceId ?? "")" }
    init(_ e: CalEvent) { calendar = e.calendar; file = e.file; recurrenceId = e.recurrenceId }
    init(calendar: String, file: String, recurrenceId: String? = nil) { self.calendar = calendar; self.file = file; self.recurrenceId = recurrenceId }
}

/// How an event's times read here: in the device's zone.
enum EventTimes {
    static func text(_ e: CalEvent) -> String {
        guard let s = e.startDate else { return e.start }
        let end = e.endDate
        let cal = Calendar.current
        if e.allDay {
            let last = end.flatMap { cal.date(byAdding: .day, value: -1, to: $0) } ?? s
            if cal.isDate(s, inSameDayAs: last) { return s.formatted(.dateTime.weekday(.wide).month(.wide).day().year()) + " · " + String(localized: "all day") }
            return "\(s.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day().year())) · " + String(localized: "all day")
        }
        guard let end else { return s.formatted(date: .abbreviated, time: .shortened) }
        if cal.isDate(s, inSameDayAs: end) {
            return "\(s.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))\n\(s.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
        }
        return "\(s.formatted(date: .abbreviated, time: .shortened)) –\n\(end.formatted(date: .abbreviated, time: .shortened))"
    }

    /// A row's short time: "09:00 – 10:00", "all day".
    static func short(_ e: CalEvent, on day: Date? = nil) -> String {
        if e.allDay { return String(localized: "all day") }
        guard let s = e.startDate else { return "" }
        let end = e.endDate ?? s
        let cal = Calendar.current
        if let day, !cal.isDate(s, inSameDayAs: day) {
            return cal.isDate(end, inSameDayAs: day) ? String(localized: "until \(end.formatted(date: .omitted, time: .shortened))") : String(localized: "all day")
        }
        return "\(s.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }

    static func repeatText(_ r: String?) -> String? {
        switch r {
        case "daily": String(localized: "Repeats every day")
        case "weekly": String(localized: "Repeats every week")
        case "monthly": String(localized: "Repeats every month")
        case "yearly": String(localized: "Repeats every year")
        case "custom": String(localized: "Repeats (a rule set elsewhere)")
        default: nil
        }
    }
}
