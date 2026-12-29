import Foundation
import HearthAPI
import HearthCache

/// `-HearthDemoAddressBook` (the UI tests and the screenshots, with `-HearthDemoAccounts -HearthSimulateOffline`): the
/// first made-up account's suite lists the calendar and the contacts, and its copy holds an address book and two
/// calendars with events around today -- so Contacts and Calendar can be shown and tested with no suite at all. Never
/// used otherwise.
@MainActor
enum DemoAddressBook {
    static let abilities = ["mailboxes", "mail-list", "mail-read", "drive-list", "drive-download", "notes-list", "notes-get", "search",
                            "contacts-list", "contacts-get", "contacts-create", "contacts-update", "contacts-delete", "contacts-restore",
                            "contacts-trash", "contacts-labels", "contacts-star", "contacts-unstar",
                            "calendars", "calendar-events", "calendar-event", "calendar-add", "calendar-update", "calendar-delete", "calendar-settings"]

    static func seed(cache root: Cache) {
        let c = root.scoped(DemoAccounts.first.id)
        c.put(Cache.indexKey, AbilityIndex(hearthd: "0.117.0", abilities: abilities.map { Ability(id: $0, path: "/api/v1/demo") }))
        func card(_ uid: String, _ given: String, _ family: String, email: String? = nil, tel: String? = nil, org: String? = nil,
                  starred: Bool = false, labels: [String] = [], birthday: String? = nil) -> Contact {
            var k = Contact(uid: uid, name: "\(given) \(family)", emails: email.map { [ContactValue(value: $0, type: "home", pref: true)] } ?? [],
                            tels: tel.map { [ContactValue(value: $0, type: "cell", pref: true)] } ?? [], org: org, starred: starred, labels: labels, birthday: birthday)
            k.n = ContactName(family: family, given: given)
            k.etag = "\"demo\""
            return k
        }
        var ann = card("ann", "Ann", "Other", email: "ann@example.net", tel: "+1 555 0100", org: "Example Co", starred: true, labels: ["Friends"], birthday: "1980-04-02")
        ann.addresses = [ContactAddress(type: "home", street: "1 Main St", city: "Springfield", region: "IL", code: "62701", country: "USA")]
        ann.note = "Met at the fair"
        let people = [
            ann,
            card("bob", "Bob", "Builder", email: "bob@example.net", tel: "+1 555 0101", labels: ["Work"]),
            card("carla", "Carla", "Diaz", email: "carla@example.org", starred: true),
            card("dan", "Dan", "Evans", tel: "+1 555 0103"),
            card("emma", "Emma", "Fischer", email: "emma@example.de", labels: ["Friends"]),
            card("frank", "Frank", "Garcia", org: "Garcia Plumbing"),
            card("grace", "Grace", "Hopper", email: "grace@example.mil", labels: ["Work"]),
            card("hiro", "Hiro", "Ito", tel: "+81 3 5555 0107"),
            card("ines", "Inès", "Jacquet", email: "ines@example.fr"),
            card("karl", "Karl", "Lund", tel: "+46 8 555 0109"),
            card("maya", "Maya", "Nair", email: "maya@example.in"),
            card("oscar", "Oscar", "Perez", email: "oscar@example.es", labels: ["Work"]),
            card("quinn", "Quinn", "Roberts", tel: "+1 555 0112"),
            card("sara", "Sara", "Smith", email: "sara@example.net", tel: "+1 555 0113"),
            card("tom", "Tom", "Ullman", email: "tom@example.com"),
            card("vera", "Vera", "Wolf", email: "vera@example.at"),
        ]
        c.put(ContactsQueue.listKey, people)
        c.put(ContactsQueue.labelsKey, [ContactLabel(name: "Friends", count: 2), ContactLabel(name: "Work", count: 3)])
        for p in people { c.put(ContactsQueue.cardKey(p.uid), p) }

        // the calendars and the events of every range the calendar opens on today
        c.put(CalendarModel.calendarsKey, CalendarList(items: [CalendarInfo(slug: "personal", name: "Personal", color: "#2F6DB5"),
                                                              CalendarInfo(slug: "work", name: "Work", color: "#2E8B57")], timezone: TimeZone.current.identifier))
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ day: Int, _ h: Int, _ m: Int = 0) -> String { CalTime.dateTime(cal.date(byAdding: .minute, value: h * 60 + m, to: cal.date(byAdding: .day, value: day, to: today)!)!) }
        func day(_ d: Int) -> String { CalTime.day(cal.date(byAdding: .day, value: d, to: today)!) }
        var standup = CalEvent(calendar: "work", file: "standup.ics", title: "Team standup", start: at(0, 9), end: at(0, 9, 30), recurring: true, color: "#2E8B57")
        standup.calendarName = "Work"; standup.repeat = "daily"
        var standup2 = standup; standup2.start = at(1, 9); standup2.end = at(1, 9, 30)
        standup2.recurrenceId = String(day(1).replacingOccurrences(of: "-", with: "")) + "T090000"
        var review = CalEvent(calendar: "work", file: "review.ics", title: "Design review", start: at(0, 9, 15), end: at(0, 10, 30), color: "#2E8B57")
        review.calendarName = "Work"
        var dentist = CalEvent(calendar: "personal", file: "dentist.ics", title: "Dentist", start: at(0, 14), end: at(0, 15), location: "12 Elm St", color: "#2F6DB5")
        dentist.calendarName = "Personal"; dentist.description = "Bring the forms"
        var lunch = CalEvent(calendar: "personal", file: "lunch.ics", title: "Lunch with Ann", start: at(1, 12), end: at(1, 13), color: "#2F6DB5")
        lunch.calendarName = "Personal"
        var holiday = CalEvent(calendar: "personal", file: "holiday.ics", title: "Holiday", start: day(2), end: day(4), allDay: true, color: "#2F6DB5")
        holiday.calendarName = "Personal"
        let events = [standup, review, dentist, standup2, lunch, holiday]
        let model = CalendarModel()
        for mode in CalendarModel.Mode.allCases { c.put(model.cacheKey(mode), events) }
    }
}
