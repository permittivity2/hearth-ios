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
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
        do {
            var e = try await api.calendarEvent(calendar: ref.calendar, file: ref.file, recurrenceId: ref.recurrenceId)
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
    init(newOn day: Date) { self.day = day; scope = .new }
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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title).accessibilityIdentifier("eventTitleField")
                    TextField("Location", text: $location).accessibilityIdentifier("eventLocationField")
                    if target.scope == .new && cm.calendars.count > 1 {
                        Picker("Calendar", selection: $calendar) {
                            ForEach(cm.calendars) { c in Text(c.title).tag(c.slug) }
                        }
                        .accessibilityIdentifier("eventCalendarPicker")
                    }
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
                    if target.scope != .occurrence {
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
                Section("Notes") {
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...10).accessibilityIdentifier("eventNotesField")
                }
                .hearthRow()
                if let error { Section { ErrorLine(message: error) }.listRowBackground(Color.clear) }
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

    private var navTitle: LocalizedStringKey {
        switch target.scope {
        case .new: "New event"
        case .single: "Edit event"
        case .series: "Edit series"
        case .occurrence: "Edit this event"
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
        } else {
            calendar = cm.calendars.first { !cm.hidden.contains($0.slug) }?.slug ?? cm.calendars.first?.slug ?? ""
            let day = target.day ?? c.startOfDay(for: Date())
            // the next whole hour on that day
            let hour = c.isDateInToday(day) ? min(c.component(.hour, from: Date()) + 1, 23) : 9
            start = c.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
            end = start.addingTimeInterval(3600)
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
            case .new:
                input.calendar = calendar.isEmpty ? nil : calendar
                input.title = title.trimmingCharacters(in: .whitespaces)
                input.start = s; input.end = e; input.allDay = allDay
                input.location = location; input.description = notes
                input.repeat = repeatRule
                _ = try await api.calendarAdd(input)
            case .single, .series, .occurrence:
                guard let ev = target.event, let o = original else { return }
                if title != o.title { input.title = title.trimmingCharacters(in: .whitespaces) }
                if location != o.location { input.location = location }
                if notes != o.notes { input.description = notes }
                if allDay != o.allDay || start != o.start || end != o.end { input.start = s; input.end = e; input.allDay = allDay }
                if target.scope != .occurrence && repeatRule != o.repeatRule { input.repeat = repeatRule }
                guard input != CalEventInput() else { dismiss(); return }
                input.etag = ev.etag
                _ = try await api.calendarUpdate(calendar: ev.calendar, file: ev.file, recurrenceId: target.scope == .occurrence ? ev.recurrenceId : nil, input)
            }
            cm.tick += 1
            dismiss()
        } catch { self.error = shownMessage(error) }
    }
}
