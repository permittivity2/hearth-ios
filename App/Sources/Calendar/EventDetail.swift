import SwiftUI
import HearthAPI
import HearthCache

/// An event's page: the title, when (in the device's zone), the calendar, where (a tap opens Maps), the notes, how it
/// repeats. Edit and Delete; for an occurrence of a series both ask first: this event only, or the whole series.
struct EventDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    let ref: EventRef
    let cm: CalendarModel
    @Binding var editing: EventEditTarget?
    @State private var event: CalEvent?
    @State private var error: String?
    @State private var askEdit = false
    @State private var askDelete = false
    @State private var confirmDelete = false
    @State private var resent: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error { ErrorLine(message: error) }
                if let e = event {
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 3).fill(cm.color(of: e.calendar)).frame(width: 6, height: 34)
                        Text(e.shownTitle).font(.title.bold()).accessibilityIdentifier("eventTitle")
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        line("clock", EventTimes.text(e), id: "eventWhen")
                        if let r = EventTimes.repeatText(e.repeat) ?? (e.recurring ? String(localized: "Part of a repeating series") : nil) {
                            line("repeat", r + (e.changed ? "\n" + String(localized: "This occurrence was changed on its own.") : ""), id: "eventRepeat")
                        }
                        line("calendar", e.calendarName ?? cm.calendars.first { $0.slug == e.calendar }?.title ?? e.calendar, id: "eventCalendar")
                        if let l = e.location, !l.isEmpty {
                            Button { openMaps(l) } label: { line("mappin.and.ellipse", l, id: "eventLocation", tint: true) }.buttonStyle(.plain)
                        }
                        if let d = e.description, !d.isEmpty { line("text.alignleft", d, id: "eventNotes") }
                        if let o = e.organizer, let em = o.email, !em.isEmpty, !e.isOrganizer || !(e.attendees ?? []).isEmpty {
                            line("person.crop.circle", String(localized: "Organizer: \(o.shown)") + (e.isOrganizer ? " " + String(localized: "(you)") : ""), id: "eventOrganizer")
                        }
                        ForEach(e.alarms ?? []) { a in line(a.isEmail ? "envelope" : "bell", a.words, id: "eventReminder") }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    if let guests = e.attendees, !guests.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Guests").font(.headline)
                            ForEach(guests) { g in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: CalAttendee.icon(g.rsvpStatus)).foregroundStyle(Theme.tint).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(g.name?.isEmpty == false ? g.name! : g.email)
                                        Text([g.name?.isEmpty == false ? g.email : nil, g.answerWords, g.isOptional ? String(localized: "optional") : nil].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(Theme.secondaryText)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("eventGuest-\(g.email.lowercased())")
                            }
                            if e.isOrganizer && (model.index.abilities.isEmpty || model.index.has("calendar-invite-resend")) {
                                Button { Task { await resend(e) } } label: { Label("Send the invitation again", systemImage: "paperplane") }
                                    .accessibilityIdentifier("resendInvitation")
                            }
                            if let resent { Text(resent).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("resendResult") }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    if let z = cm.suiteZone, z.identifier != TimeZone.current.identifier {
                        Text("Times are shown in this device's zone (\(TimeZone.current.identifier)); the suite keeps its calendar in \(z.identifier).")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                } else if error == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding()
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let e = event, model.index.abilities.isEmpty || model.index.canEditCalendar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") { if e.recurring { askEdit = true } else { edit(e, scope: .single) } }
                        .accessibilityIdentifier("editEventButton")
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button(role: .destructive) { if e.recurring { askDelete = true } else { confirmDelete = true } } label: { Label("Delete", systemImage: "trash") }
                        .accessibilityIdentifier("deleteEventButton")
                }
            }
        }
        .confirmationDialog("Change a repeating event", isPresented: $askEdit, titleVisibility: .visible) {
            Button("This event only") { if let e = event { edit(e, scope: .occurrence) } }.accessibilityIdentifier("scopeOne")
            Button("All events in the series") { if let e = event { edit(e, scope: .series) } }.accessibilityIdentifier("scopeAll")
        }
        .confirmationDialog("Delete a repeating event", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Delete this event only", role: .destructive) { Task { await delete(series: false) } }.accessibilityIdentifier("deleteOne")
            Button("Delete all events in the series", role: .destructive) { Task { await delete(series: true) } }.accessibilityIdentifier("deleteAll")
        }
        .confirmationDialog("Delete this event?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete(series: true) } }.accessibilityIdentifier("confirmDeleteEvent")
        }
        .task(id: "\(ref.id)-\(editing == nil)-\(cm.tick)") { if editing == nil { await load() } }
    }

    private func line(_ icon: String, _ text: String, id: String, tint: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.tint).frame(width: 22)
            Text(text).foregroundStyle(tint ? Theme.tint : Color.primary).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func openMaps(_ q: String) {
        var c = URLComponents(string: "https://maps.apple.com/")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        if let u = c.url { openURL(u) }
    }

    private func edit(_ e: CalEvent, scope: EventEditTarget.Scope) {
        Task {
            switch scope {
            case .series:
                // the series' own fields (its first start, its repeat), not this occurrence's
                guard let api = model.api else { return }
                do { let master = try await api.calendarEvent(calendar: e.calendar, file: e.file); editing = EventEditTarget(event: master, scope: .series) }
                catch { self.error = shownMessage(error) }
            case .occurrence:
                guard let key = e.occurrenceKey(suiteZone: cm.suiteZone) else { editing = EventEditTarget(event: e, scope: .single); return }
                var one = e
                if one.recurrenceId == nil, let api = model.api {
                    // the first occurrence: read it as an occurrence (its own etag)
                    if let o = try? await api.calendarEvent(calendar: e.calendar, file: e.file, recurrenceId: key) { one = o }
                }
                one.recurrenceId = key
                editing = EventEditTarget(event: one, scope: .occurrence)
            case .single, .new:
                editing = EventEditTarget(event: e, scope: .single)
            }
        }
    }

    private func resend(_ e: CalEvent) async {
        guard let api = model.api else { return }
        do {
            let r = try await api.calendarInviteResend(calendar: e.calendar, file: e.file)
            resent = r.invitations?.words ?? String(localized: "Sent again.")
            error = nil
        } catch { self.error = shownMessage(error) }
    }

    private func delete(series: Bool) async {
        guard let api = model.api, let e = event else { return }
        do {
            if series || !e.recurring {
                try await api.calendarDelete(calendar: e.calendar, file: e.file, etag: e.etag)
            } else {
                guard let key = e.occurrenceKey(suiteZone: cm.suiteZone) else { return }
                try await api.calendarDelete(calendar: e.calendar, file: e.file, recurrenceId: key)
            }
            cm.tick += 1
            dismiss()
        } catch { self.error = shownMessage(error) }
    }

    private func load() async {
        // the row first (from the range shown), then the event as the suite reads it
        if event == nil {
            event = cm.rows.values.lazy.flatMap { $0 }.first { $0.calendar == ref.calendar && $0.file == ref.file && $0.recurrenceId == ref.recurrenceId }
        }
        guard let api = model.api else { return }
        // moved to another calendar from the editor: read it where it went
        let place = (cm.moved?.file == ref.file) ? cm.moved! : ref
        do {
            var e = try await api.calendarEvent(calendar: place.calendar, file: place.file, recurrenceId: ref.recurrenceId)
            // the series' read carries no occurrence: keep the row's start (this occurrence's day), its repeat from the read
            if ref.recurrenceId == nil, let row = event, row.recurring, row.start != e.start, e.recurrenceId == nil {
                e.start = row.start; e.end = row.end
            }
            event = e; error = nil
        } catch {
            if event == nil { self.error = shownMessage(error) }
        }
    }
}

/// What the editor works on: a new event on a day, one event, the series of a repeating one, or one occurrence of it.
struct EventEditTarget: Identifiable {
    enum Scope { case new, single, series, occurrence }
    let id = UUID()
    var event: CalEvent?
    var scope: Scope
    var day: Date?
    /// A new event filled in (from a message: its subject and text).
    var title: String?
    var notes: String?
    /// 0.8.0, from a message: the start the rules or the AI found, a whole day, where.
    var start: Date?
    var allDay: Bool?
    var location: String?
    /// The calendar AI's suggestion this completes ("Edit calendar entry"): saved with save-suggestion.
    var suggestion: String?
    init(newOn day: Date) { self.day = day; scope = .new }
    /// A new event as a message fills it (`EventPrefill`).
    init(prefill p: EventPrefill) {
        scope = .new
        day = Calendar.current.startOfDay(for: p.start ?? Date())
        title = p.title; notes = p.notes; start = p.start; allDay = p.allDay; location = p.location; suggestion = p.suggestion
    }
    init(event: CalEvent, scope: Scope) { self.event = event; self.scope = scope }
}

/// A new event, or a change: title, calendar (new ones), whole day or times, start and end, repeat (not for one
/// occurrence), where, notes. Only what changed is sent, with the etag read (a change made meanwhile is refused in the
/// suite's words, nothing overwritten).
struct EventEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: EventEditTarget
    let cm: CalendarModel
    @State private var title = ""
    @State private var calendar = ""
    @State private var allDay = false
    @State private var start = Date()
    @State private var end = Date()
    @State private var repeatRule = "none"
    @State private var location = ""
    @State private var notes = ""
    @State private var error: String?
    @State private var saving = false
    @State private var started = false
    @State private var ready = false
    @State private var original: (title: String, allDay: Bool, start: Date, end: Date, repeatRule: String, location: String, notes: String)?
    @State private var guests: [CalAttendee] = []
    @State private var originalGuests: [CalAttendee] = []
    @State private var newGuest = ""
    @State private var alarms: [CalAlarm] = []
    @State private var originalAlarms: [CalAlarm] = []
    @State private var originalCalendar = ""
    @State private var askReminder: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title).accessibilityIdentifier("eventTitleField")
                    TextField("Location", text: $location).accessibilityIdentifier("eventLocationField")
                    // a suggestion goes into the calendar picked here where save-suggestion takes `calendar` (hearthd 0.124.0)
                    if (target.suggestion == nil || model.index.saveSuggestionTakesCalendar) && target.scope != .occurrence && cm.calendars.count > 1 && (target.scope == .new || model.index.abilities.isEmpty || model.index.hasGuests) {
                        Picker("Calendar", selection: $calendar) {
                            ForEach(cm.calendars) { c in Text(c.title).tag(c.slug) }
                        }
                        .accessibilityIdentifier("eventCalendarPicker")
                    }
                } footer: {
                    if target.scope == .series && calendar != originalCalendar { Text("The whole series moves to \(cm.calendars.first { $0.slug == calendar }?.title ?? calendar).") }
                }
                .hearthRow()
                Section {
                    Toggle("All day", isOn: $allDay).accessibilityIdentifier("allDayToggle")
                    DatePicker("Starts", selection: $start, displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                        .accessibilityIdentifier("eventStart")
                        .onChange(of: start) { old, new in
                            // the end moves with the start, the length kept -- a change the person made, not the
                            // form's own filling in (which would move the end by the time since now)
                            guard ready else { return }
                            end = end.addingTimeInterval(new.timeIntervalSince(old))
                        }
                    DatePicker("Ends", selection: $end, in: start..., displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                        .accessibilityIdentifier("eventEnd")
                    if target.scope != .occurrence && target.suggestion == nil {
                        Picker("Repeat", selection: $repeatRule) {
                            Text("Never").tag("none")
                            Text("Every day").tag("daily")
                            Text("Every week").tag("weekly")
                            Text("Every month").tag("monthly")
                            Text("Every year").tag("yearly")
                            if repeatRule == "custom" || original?.repeatRule == "custom" { Text("Custom (kept)").tag("custom") }
                        }
                        .accessibilityIdentifier("eventRepeatPicker")
                    }
                } footer: {
                    if target.scope == .occurrence { Text("Only this occurrence changes; the rest of the series stays.") }
                    else if target.scope == .series { Text("Every occurrence of the series changes. A new start or repeat makes the series whole again: occurrences changed or deleted one by one go back to the rule.") }
                }
                .hearthRow()
                if showsGuests && target.scope != .occurrence && target.suggestion == nil { guestsSection }
                if showsGuests && target.suggestion == nil { remindersSection }
                if target.suggestion != nil {
                    Section { EmptyView() } footer: { Text("The suite's calendar AI proposed this from the message; Save puts it in your first calendar as you see it here.") }
                }
                Section("Notes") {
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...10).accessibilityIdentifier("eventNotesField")
                }
                .hearthRow()
                if let error { Section { ErrorLine(message: error).accessibilityIdentifier("eventError") }.listRowBackground(Color.clear) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("saveEventButton")
                }
            }
            .onAppear(perform: begin)
        }
    }

    /// Guests and reminders where the suite takes them (hearthd 0.120.0).
    private var showsGuests: Bool { model.index.abilities.isEmpty || model.index.hasGuests }

    private var guestsSection: some View {
        Section {
            ForEach(guests) { g in
                HStack {
                    Image(systemName: CalAttendee.icon(g.rsvpStatus)).foregroundStyle(Theme.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.name?.isEmpty == false ? "\(g.name!) <\(g.email)>" : g.email).lineLimit(1).truncationMode(.middle)
                        Text(g.answerWords).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Menu {
                        Button { setRole(g, "required") } label: { if g.isOptional { Text("Required") } else { Label("Required", systemImage: "checkmark") } }
                        Button { setRole(g, "optional") } label: { if g.isOptional { Label("Optional", systemImage: "checkmark") } else { Text("Optional") } }
                        Button(role: .destructive) { guests.removeAll { $0.id == g.id } } label: { Label("Remove", systemImage: "trash") }
                    } label: {
                        Text(g.isOptional ? "Optional" : "Required").font(.caption)
                    }
                    .accessibilityIdentifier("guestRole-\(g.email.lowercased())")
                }
                .accessibilityIdentifier("guest-\(g.email.lowercased())")
            }
            .onDelete { guests.remove(atOffsets: $0) }
            HStack {
                TextField("Add a guest: any email address", text: $newGuest)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit(addGuest)
                    .accessibilityIdentifier("guestField")
                Button("Add", action: addGuest)
                    .disabled(!ReplyFrom.looksLikeAddress(newGuest.trimmingCharacters(in: .whitespaces)))
                    .accessibilityIdentifier("addGuestButton")
            }
        } header: { Text("Guests") } footer: {
            Text(guests.isEmpty ? "Saving with guests mails each one the invitation from your address; they answer from any mail program." : "Saving mails the invitation to new guests and the change to the others; a guest taken off is told it is off.")
        }
        .hearthRow()
    }

    private var remindersSection: some View {
        Section {
            ForEach(alarms) { a in
                Label(a.words, systemImage: a.isEmail ? "envelope" : "bell")
                    .accessibilityIdentifier("reminder-\(a.minutesBefore.map(String.init) ?? "x")-\(a.action ?? "")")
            }
            .onDelete { alarms.remove(atOffsets: $0) }
            Button { askReminder = "display" } label: { Label("Add a notification", systemImage: "bell.badge") }
                .accessibilityIdentifier("addReminderMenu")
                .confirmationDialog("Notification", isPresented: reminderAsked("display"), titleVisibility: .visible) {
                    ForEach(CalAlarm.choices, id: \.self) { m in Button(CalAlarm.lead(m)) { addAlarm(m, "display") } }
                }
            Button { askReminder = "email" } label: { Label("Add an email reminder", systemImage: "envelope.badge") }
                .accessibilityIdentifier("addEmailReminder")
                .confirmationDialog("Email reminder", isPresented: reminderAsked("email"), titleVisibility: .visible) {
                    ForEach(CalAlarm.choices, id: \.self) { m in Button(CalAlarm.lead(m)) { addAlarm(m, "email") } }
                }
        } header: { Text("Reminders") } footer: {
            Text("A notification reminder shows on the devices that keep this calendar (here too); an email one is mailed by the suite.")
        }
        .hearthRow()
    }

    private func reminderAsked(_ kind: String) -> Binding<Bool> {
        Binding(get: { askReminder == kind }, set: { if !$0 && askReminder == kind { askReminder = nil } })
    }

    private func setRole(_ g: CalAttendee, _ role: String) {
        if let i = guests.firstIndex(where: { $0.id == g.id }) { guests[i].role = role }
    }

    private func addGuest() {
        let a = newGuest.trimmingCharacters(in: .whitespaces)
        guard ReplyFrom.looksLikeAddress(a) else { return }
        if !guests.contains(where: { $0.email.lowercased() == a.lowercased() }) { guests.append(CalAttendee(email: a)) }
        newGuest = ""
    }

    private func addAlarm(_ minutes: Int, _ action: String) {
        let a = CalAlarm(minutesBefore: minutes, action: action)
        if !alarms.contains(a) { alarms.append(a) }
        if action == "display" { Task { _ = await Notifier.requestPermission() } }
    }

    private var navTitle: LocalizedStringKey {
        if target.suggestion != nil { return "Edit calendar entry" }
        switch target.scope {
        case .new: return "New event"
        case .single: return "Edit event"
        case .series: return "Edit series"
        case .occurrence: return "Edit this event"
        }
    }

    private func begin() {
        guard !started else { return }
        started = true
        let c = Calendar.current
        if let e = target.event {
            title = e.title ?? ""
            calendar = e.calendar
            allDay = e.allDay
            start = e.startDate ?? Date()
            let rawEnd = e.endDate ?? start.addingTimeInterval(3600)
            // a whole day's end is exclusive in the API; the form shows the last day
            end = allDay ? (c.date(byAdding: .day, value: -1, to: rawEnd) ?? start) : rawEnd
            if end < start { end = start }
            repeatRule = e.repeat ?? (e.recurring ? "custom" : "none")
            location = e.location ?? ""
            notes = e.description ?? ""
            original = (title, allDay, start, end, repeatRule, location, notes)
            guests = e.attendees ?? []; originalGuests = guests
            alarms = e.alarms ?? []; originalAlarms = alarms
            originalCalendar = e.calendar
        } else {
            calendar = cm.calendars.first { !cm.hidden.contains($0.slug) }?.slug ?? cm.calendars.first?.slug ?? ""
            let day = target.day ?? c.startOfDay(for: Date())
            // the next whole hour on that day
            let hour = c.isDateInToday(day) ? min(c.component(.hour, from: Date()) + 1, 23) : 9
            start = c.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
            end = start.addingTimeInterval(3600)
            title = target.title ?? ""
            notes = target.notes ?? ""
            location = target.location ?? ""
            allDay = target.allDay ?? false
            if let s = target.start {
                start = s
                end = allDay ? s : s.addingTimeInterval(3600)
            }
        }
        // the onChange of the filling in comes after this pass
        DispatchQueue.main.async { ready = true }
    }

    private func times() -> (String, String) {
        let c = Calendar.current
        if allDay {
            let s = c.startOfDay(for: start)
            let lastDay = max(c.startOfDay(for: end), s)
            return (CalTime.day(s), CalTime.day(c.date(byAdding: .day, value: 1, to: lastDay)!))
        }
        return (CalTime.dateTime(start), CalTime.dateTime(max(end, start)))
    }

    private func save() async {
        guard let api = model.api else { return }
        saving = true
        defer { saving = false }
        var input = CalEventInput()
        let (s, e) = times()
        do {
            switch target.scope {
            case .new where target.suggestion != nil:
                let into = model.index.saveSuggestionTakesCalendar && !calendar.isEmpty ? calendar : nil
                try await api.saveSuggestion(target.suggestion!, edits: SuggestionEdits(title: title.trimmingCharacters(in: .whitespaces), start: s, end: e,
                                                                                        location: location, allDay: allDay, description: notes, calendar: into))
                if let into, let name = cm.calendars.first(where: { $0.slug == into })?.title {
                    cm.notice = String(localized: "Saved to \(name).")
                } else {
                    cm.notice = String(localized: "Saved to your calendar.")
                }
            case .new:
                input.calendar = calendar.isEmpty ? nil : calendar
                input.title = title.trimmingCharacters(in: .whitespaces)
                input.start = s; input.end = e; input.allDay = allDay
                input.location = location; input.description = notes
                input.repeat = repeatRule
                if !guests.isEmpty { input.attendees = guests }
                if !alarms.isEmpty { input.alarms = alarms }
                let saved = try await api.calendarAdd(input)
                cm.notice = saved.invitations?.words
            case .single, .series, .occurrence:
                guard let ev = target.event, let o = original else { return }
                if title != o.title { input.title = title.trimmingCharacters(in: .whitespaces) }
                if location != o.location { input.location = location }
                if notes != o.notes { input.description = notes }
                if allDay != o.allDay || start != o.start || end != o.end { input.start = s; input.end = e; input.allDay = allDay }
                if target.scope != .occurrence && repeatRule != o.repeatRule { input.repeat = repeatRule }
                if target.scope != .occurrence && guests != originalGuests { input.attendees = guests }
                if alarms != originalAlarms { input.alarms = alarms }
                if target.scope != .occurrence && !calendar.isEmpty && calendar != originalCalendar { input.toCalendar = calendar }
                guard input != CalEventInput() else { dismiss(); return }
                input.etag = ev.etag
                let saved = try await api.calendarUpdate(calendar: ev.calendar, file: ev.file, recurrenceId: target.scope == .occurrence ? ev.recurrenceId : nil, input)
                cm.notice = saved.invitations?.words
                if let moved = input.toCalendar { cm.moved = EventRef(calendar: saved.calendar.isEmpty ? moved : saved.calendar, file: saved.file.isEmpty ? ev.file : saved.file) }
            }
            cm.tick += 1
            Task { await model.scheduleAlarms() }
            dismiss()
        } catch { self.error = shownMessage(error) }
    }
}
