import SwiftUI
import HearthAPI
import HearthCache

/// Calendar: Month, Week, Day and Agenda over the account's calendars (each switched on or off on this device), Today,
/// back and forward, a new event, an event's page. Times show in the device's zone. On an iPad the month's days carry
/// their events' titles; on an iPhone dots, with the chosen day's events under the month.
struct CalendarRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var cm = CalendarModel()
    @State private var editing: EventEditTarget?
    @State private var showSuggestions = false
    @State private var showInvitations = false
    @State private var showManage = false
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        MoreAwareStack {
            VStack(spacing: 0) {
                header
                if cm.calendarsLoaded && cm.calendars.isEmpty {
                    noCalendar
                } else {
                    content
                }
            }
            .background(Theme.background)
            .navigationTitle("Calendar")
            .titleWithInvites(String(localized: "Calendar"), enabled: model.active?.invites != nil)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .navigationDestination(for: EventRef.self) { ref in
                EventDetail(ref: ref, cm: cm, editing: $editing)
            }
        }
        .tint(Theme.tint)
        .sheet(item: $editing, onDismiss: { cm.tick += 1 }) { EventEditor(target: $0, cm: cm) }
        .sheet(isPresented: $showSuggestions, onDismiss: { cm.tick += 1 }) { SuggestionsView() }
        .sheet(isPresented: $showInvitations, onDismiss: { cm.tick += 1 }) { InvitationsView(cm: cm) }
        .sheet(isPresented: $showManage) { CalendarsManageView(cm: cm) }
        .alert("New calendar", isPresented: $naming) {
            TextField("Name", text: $newName).accessibilityIdentifier("newCalendarName")
            Button("Make") { Task { await makeCalendar() } }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: "\(model.refreshTick)-\(model.active?.id ?? "")") { await cm.loadCalendars(model); await cm.load(model); await loadWaiting() }
        .task(id: "\(cm.mode.rawValue)-\(cm.selected.timeIntervalSince1970)-\(cm.tick)") { await cm.load(model) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Today") { cm.today() }.accessibilityIdentifier("calendarToday")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Section("Show") {
                    ForEach(cm.calendars) { c in
                        Button { cm.setHidden(c.slug, !cm.hidden.contains(c.slug), cache: model.cache) } label: {
                            Label(c.title, systemImage: cm.hidden.contains(c.slug) ? "circle" : "checkmark.circle.fill")
                        }
                        .accessibilityIdentifier("calendarToggle-\(c.title)")
                    }
                }
                if model.index.abilities.isEmpty || model.index.has("calendar-create") {
                    Button { newName = ""; naming = true } label: { Label("New calendar", systemImage: "plus") }
                }
                if model.index.hasCalendarSuggestions {
                    Button { showSuggestions = true } label: { Label("Suggestions from mail", systemImage: "sparkles") }
                }
                if model.index.abilities.isEmpty || model.index.hasInvitations {
                    Button { showInvitations = true } label: {
                        Label(cm.invitationsWaiting > 0 ? "Invitations (\(cm.invitationsWaiting))" : "Invitations", systemImage: "envelope.open")
                    }
                    .accessibilityIdentifier("invitationsButton")
                }
                if (model.index.abilities.isEmpty || model.index.canChangeCalendars) && !cm.calendars.isEmpty {
                    Button { showManage = true } label: { Label("Edit calendars", systemImage: "slider.horizontal.3") }
                        .accessibilityIdentifier("editCalendarsButton")
                }
            } label: { Image(systemName: "calendar.badge.checkmark") }
            .accessibilityLabel("Calendars")
            .accessibilityIdentifier("calendarsMenu")
        }
        if (model.index.abilities.isEmpty || model.index.canEditCalendar) && !cm.calendars.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = EventEditTarget(newOn: cm.selected) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New event")
                    .accessibilityIdentifier("newEventButton")
            }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Picker("View", selection: $cm.mode) {
                ForEach(CalendarModel.Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("calendarMode")
            HStack {
                Button { cm.step(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous").accessibilityIdentifier("calendarPrevious")
                Spacer()
                Text(cm.title).font(.headline).accessibilityIdentifier("calendarTitle")
                Spacer()
                Button { cm.step(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next").accessibilityIdentifier("calendarNext")
            }
            if cm.invitationsWaiting > 0 {
                Button { showInvitations = true } label: {
                    Label(cm.invitationsWaiting == 1 ? "1 invitation waits for your answer" : "\(cm.invitationsWaiting) invitations wait for your answer", systemImage: "envelope.badge")
                        .font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("invitationsBanner")
            }
            if let n = cm.notice {
                Text(n).font(.footnote).foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("calendarNotice")
            }
            if cm.updated != nil || cm.error != nil {
                VStack(alignment: .leading, spacing: 2) {
                    CacheAgeLine(updated: cm.updated, offline: cm.error != nil)
                    if let e = cm.error { ErrorLine(message: e) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        let list = cm.events()
        switch cm.mode {
        case .month:
            MonthView(cm: cm, events: list, wide: sizeClass == .regular)
        case .week:
            TimeGrid(cm: cm, days: cm.days(from: cm.range(.week).0, to: cm.range(.week).1), events: list)
        case .day:
            TimeGrid(cm: cm, days: [cm.selected], events: list)
        case .agenda:
            AgendaView(cm: cm, events: list)
        }
    }

    private var noCalendar: some View {
        VStack(spacing: 16) {
            EmptyState(systemImage: "calendar", text: "No calendar yet")
            Button("Make a calendar") { newName = String(localized: "Calendar"); naming = true }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("makeCalendarButton")
            Spacer()
        }
    }

    /// How many invitations wait (the banner and the menu's count).
    private func loadWaiting() async {
        guard model.index.hasInvitations, let api = model.api, let l = try? await api.calendarInvitations() else { return }
        cm.invitationsWaiting = l.waiting ?? l.items.filter { $0.state == "new" }.count
        model.cache.put(InvitationsView.cacheKey, l.items)
    }

    private func makeCalendar() async {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let api = model.api else { return }
        do { _ = try await api.calendarCreate(name: name); await cm.loadCalendars(model); cm.tick += 1 }
        catch { cm.error = shownMessage(error) }
    }
}

// MARK: month

struct MonthView: View {
    @Environment(AppModel.self) private var model
    let cm: CalendarModel
    let events: [CalEvent]
    let wide: Bool

    var body: some View {
        let (start, _) = cm.range(.month)
        let days = cm.days(from: start, to: cm.cal.date(byAdding: .day, value: 41, to: start)!)
        let month = cm.cal.component(.month, from: cm.selected)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(weekdaySymbol(i)).font(.caption2.weight(.semibold)).foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 4)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 1) {
                ForEach(days, id: \.self) { d in
                    dayCell(d, inMonth: cm.cal.component(.month, from: d) == month)
                }
            }
            .background(Theme.separator)
            if !wide {
                DayList(cm: cm, day: cm.selected, events: events).padding(.top, 8)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, wide ? 12 : 4)
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in
            if abs(v.translation.width) > abs(v.translation.height) { cm.step(v.translation.width < 0 ? 1 : -1) }
        })
    }

    private func weekdaySymbol(_ i: Int) -> String {
        let symbols = cm.cal.veryShortStandaloneWeekdaySymbols
        return symbols[(i + cm.cal.firstWeekday - 1) % 7]
    }

    private func dayCell(_ d: Date, inMonth: Bool) -> some View {
        let todays = cm.events(on: d, from: events)
        let isToday = cm.cal.isDateInToday(d)
        let isSelected = cm.cal.isDate(d, inSameDayAs: cm.selected)
        return Button {
            cm.selected = d
            if wide { cm.mode = .day }
        } label: {
            VStack(alignment: wide ? .leading : .center, spacing: 2) {
                Text(d.formatted(.dateTime.day()))
                    .font(.callout.weight(isToday ? .bold : .regular))
                    .foregroundStyle(isToday ? Color.white : (inMonth ? Color.primary : Theme.secondaryText))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(isToday ? Theme.accent : (isSelected && !wide ? Theme.cardRaised : .clear)))
                if wide {
                    ForEach(todays.prefix(3)) { e in
                        Text(e.shownTitle).font(.caption2).lineLimit(1)
                            .padding(.horizontal, 3).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 3).fill(cm.color(of: e.calendar).opacity(0.35)))
                    }
                    if todays.count > 3 { Text("+\(todays.count - 3)").font(.caption2).foregroundStyle(Theme.secondaryText) }
                } else {
                    HStack(spacing: 2) {
                        ForEach(todays.prefix(3)) { e in Circle().fill(cm.color(of: e.calendar)).frame(width: 5, height: 5) }
                    }
                    .frame(height: 6)
                }
                Spacer(minLength: 0)
            }
            .padding(4)
            .frame(maxWidth: .infinity, minHeight: wide ? 96 : 50, alignment: .top)
            .background(isSelected && wide ? Theme.cardRaised : Theme.card)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(d.formatted(date: .complete, time: .omitted)), \(todays.count) events")
        .accessibilityIdentifier("day-\(CalTime.day(d))")
    }
}

/// One day's events as rows (under the iPhone's month).
struct DayList: View {
    let cm: CalendarModel
    let day: Date
    let events: [CalEvent]
    var body: some View {
        let todays = cm.events(on: day, from: events)
        List {
            Section {
                if todays.isEmpty { Text("No events").foregroundStyle(Theme.secondaryText).listRowBackground(Color.clear) }
                ForEach(todays) { e in EventRow(cm: cm, event: e, day: day) }
            } header: { Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day())) }
        }
        .hearthList()
        .listStyle(.plain)
        .accessibilityIdentifier("dayList")
    }
}

struct EventRow: View {
    let cm: CalendarModel
    let event: CalEvent
    var day: Date? = nil
    var body: some View {
        NavigationLink(value: EventRef(event)) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(cm.color(of: event.calendar)).frame(width: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.shownTitle).font(.body.weight(.semibold)).lineLimit(1)
                    Text(EventTimes.short(event, on: day)).font(.caption).foregroundStyle(Theme.secondaryText)
                    if let l = event.location, !l.isEmpty { Text(l).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if event.recurring { Image(systemName: "repeat").font(.caption).foregroundStyle(Theme.secondaryText) }
            }
            .padding(.vertical, 2)
        }
        .hearthRow()
        .accessibilityIdentifier("event-\(event.shownTitle)")
    }
}

// MARK: agenda

struct AgendaView: View {
    let cm: CalendarModel
    let events: [CalEvent]
    var body: some View {
        let (start, end) = cm.range(.agenda)
        let days = cm.days(from: start, to: end).filter { !cm.events(on: $0, from: events).isEmpty }
        List {
            if days.isEmpty && !cm.loading {
                EmptyState(systemImage: "calendar", text: "Nothing in the next 60 days").listRowBackground(Color.clear)
            }
            ForEach(days, id: \.self) { d in
                Section {
                    ForEach(cm.events(on: d, from: events)) { e in EventRow(cm: cm, event: e, day: d) }
                } header: {
                    Text(cm.cal.isDateInToday(d) ? String(localized: "Today") : d.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                }
            }
        }
        .hearthList()
        .accessibilityIdentifier("agendaList")
    }
}

// MARK: week and day

/// Days side by side, an hour a row: whole-day events on top, timed ones as blocks at their hours (overlapping ones
/// side by side), a line at the current time. Scrolls to the morning.
struct TimeGrid: View {
    let cm: CalendarModel
    let days: [Date]
    let events: [CalEvent]
    private let hourHeight: CGFloat = 48
    private let gutter: CGFloat = 44

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer().frame(width: gutter)
                ForEach(days, id: \.self) { d in
                    Button { cm.selected = d; cm.mode = .day } label: {
                        VStack(spacing: 0) {
                            Text(d.formatted(.dateTime.weekday(.abbreviated))).font(.caption2).foregroundStyle(Theme.secondaryText)
                            Text(d.formatted(.dateTime.day())).font(.callout.weight(cm.cal.isDateInToday(d) ? .bold : .regular))
                                .foregroundStyle(cm.cal.isDateInToday(d) ? Theme.tint : .primary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .disabled(days.count == 1)
                }
            }
            allDayRow
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { h in
                                HStack(alignment: .top, spacing: 0) {
                                    Text(hourLabel(h)).font(.caption2).foregroundStyle(Theme.secondaryText).frame(width: gutter - 4, alignment: .trailing).padding(.trailing, 4)
                                        .offset(y: -6)
                                    Rectangle().fill(Theme.separator).frame(height: 1).frame(maxWidth: .infinity)
                                }
                                .frame(height: hourHeight, alignment: .top)
                                .id("hour-\(h)")
                            }
                        }
                        GeometryReader { geo in
                            let colWidth = (geo.size.width - gutter) / CGFloat(max(days.count, 1))
                            ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                                dayColumn(d, width: colWidth).offset(x: gutter + CGFloat(i) * colWidth)
                            }
                        }
                        .frame(height: hourHeight * 24)
                    }
                }
                .onAppear { proxy.scrollTo("hour-7", anchor: .top) }
                .accessibilityIdentifier("timeGrid")
            }
        }
        .gesture(DragGesture(minimumDistance: 40).onEnded { v in
            if abs(v.translation.width) > abs(v.translation.height) * 2 { cm.step(v.translation.width < 0 ? 1 : -1) }
        })
    }

    private var allDayRow: some View {
        let whole = days.map { d in cm.events(on: d, from: events).filter { $0.allDay || spansWholeDay($0, d) } }
        return Group {
            if whole.contains(where: { !$0.isEmpty }) {
                HStack(alignment: .top, spacing: 0) {
                    Text("all day").font(.caption2).foregroundStyle(Theme.secondaryText).frame(width: gutter)
                    ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                        VStack(spacing: 2) {
                            ForEach(whole[i]) { e in
                                NavigationLink(value: EventRef(e)) {
                                    Text(e.shownTitle).font(.caption2).lineLimit(1).padding(.horizontal, 3)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 3).fill(cm.color(of: e.calendar).opacity(0.4)))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("event-\(e.shownTitle)")
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 1)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func spansWholeDay(_ e: CalEvent, _ d: Date) -> Bool {
        guard !e.allDay, let s = e.startDate, let end = e.endDate else { return false }
        let start = cm.cal.startOfDay(for: d)
        return s <= start && end >= cm.cal.date(byAdding: .day, value: 1, to: start)!
    }

    private func dayColumn(_ d: Date, width: CGFloat) -> some View {
        let timed = cm.events(on: d, from: events).filter { !$0.allDay && !spansWholeDay($0, d) }
        let dayStart = cm.cal.startOfDay(for: d)
        let dayEnd = cm.cal.date(byAdding: .day, value: 1, to: dayStart)!
        let spans = timed.map { e -> (start: Date, end: Date) in
            (max(e.startDate ?? dayStart, dayStart), min(e.endDate ?? dayEnd, dayEnd))
        }
        let slots = DayLayout.columns(spans)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(timed.enumerated()), id: \.element.id) { i, e in
                let top = CGFloat(spans[i].start.timeIntervalSince(dayStart) / 3600) * hourHeight
                let height = max(CGFloat(spans[i].end.timeIntervalSince(spans[i].start) / 3600) * hourHeight, 18)
                let w = (width - 2) / CGFloat(slots[i].of)
                NavigationLink(value: EventRef(e)) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(e.shownTitle).font(.caption2.weight(.semibold)).lineLimit(height > 30 ? 2 : 1)
                        if height > 34 { Text(spans[i].start.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(Theme.secondaryText) }
                    }
                    .padding(3)
                    .frame(width: w - 2, height: height - 2, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 4).fill(cm.color(of: e.calendar).opacity(0.35)))
                    .overlay(alignment: .leading) { Rectangle().fill(cm.color(of: e.calendar)).frame(width: 3) }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .offset(x: CGFloat(slots[i].column) * w + 1, y: top + 1)
                .accessibilityIdentifier("event-\(e.shownTitle)")
            }
            if cm.cal.isDateInToday(d) {
                let now = CGFloat(Date().timeIntervalSince(dayStart) / 3600) * hourHeight
                Rectangle().fill(Color.red).frame(width: width, height: 2).offset(y: now)
            }
        }
        .frame(width: width, height: hourHeight * 24, alignment: .topLeading)
    }

    private func hourLabel(_ h: Int) -> String {
        guard h > 0 else { return "" }
        var c = DateComponents(); c.hour = h
        return (cm.cal.date(from: c) ?? Date()).formatted(.dateTime.hour())
    }
}

// MARK: suggestions

/// The suite's AI read incoming mail and proposed events (for an account that turned it on at the calendar's page):
/// Save makes the event in the first calendar, Dismiss drops the proposal. A suite without the calendar's AI says so.
struct SuggestionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var items: [CalSuggestion] = []
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                if let error { ErrorLine(message: error).listRowBackground(Color.clear) }
                if loaded && items.isEmpty && error == nil { EmptyState(systemImage: "sparkles", text: "No suggestions").listRowBackground(Color.clear) }
                ForEach(items) { s in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.title ?? "").font(.body.weight(.semibold))
                        if let w = s.when { Text(w).font(.caption) }
                        if let w = s.where, !w.isEmpty { Text(w).font(.caption).foregroundStyle(Theme.secondaryText) }
                        if let subj = s.subject { Text("From: \(s.sender ?? "") -- \(subj)").font(.caption2).foregroundStyle(Theme.secondaryText).lineLimit(2) }
                        HStack {
                            Button("Save") { act(s, save: true) }
                            Button("Dismiss", role: .destructive) { act(s, save: false) }
                        }
                        .buttonStyle(.borderless).font(.footnote)
                    }
                    .hearthRow()
                }
            }
            .hearthList()
            .navigationTitle("Suggestions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        guard let api = model.api else { return }
        do { items = try await api.calendarSuggestions(); error = nil } catch { self.error = shownMessage(error) }
        loaded = true
    }

    private func act(_ s: CalSuggestion, save: Bool) {
        guard let api = model.api else { return }
        Task {
            do {
                if save { _ = try await api.saveSuggestion(s.token) } else { try await api.dismissSuggestion(s.token) }
                items.removeAll { $0.token == s.token }
            } catch { self.error = shownMessage(error) }
        }
    }
}
