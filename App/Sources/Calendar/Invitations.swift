import SwiftUI
import HearthAPI
import HearthCache

/// Invitations to the account from people of the suite (`calendar-invitations`): each with its time, the organizer,
/// where, and Yes / Maybe / No (`calendar-invitation-answer`: yes and maybe put the event in a calendar, no takes it
/// out; the organizer sees the answer at once). An account with no calendar yet is offered one first.
struct InvitationsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let cm: CalendarModel
    @State private var items: [CalInvitation] = []
    @State private var loaded = false
    @State private var showAll = false
    @State private var error: String?
    @State private var working: Int64?
    @State private var needsCalendar: (CalInvitation, String)?

    static let cacheKey = "cal:invitations"

    var body: some View {
        NavigationStack {
            List {
                if let error { ErrorLine(message: error).listRowBackground(Color.clear).accessibilityIdentifier("invitationError") }
                if loaded && items.isEmpty {
                    EmptyState(systemImage: "envelope.open", text: showAll ? "No invitations" : "No invitation waits").listRowBackground(Color.clear)
                }
                ForEach(items) { inv in
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(inv.title ?? String(localized: "(no title)")).font(.headline)
                            Text(EventTimes.text(inv.asEvent)).font(.subheadline)
                            if let o = inv.organizer { Text("From \(o.shown)").font(.caption).foregroundStyle(Theme.secondaryText) }
                            if let l = inv.location, !l.isEmpty { Label(l, systemImage: "mappin.and.ellipse").font(.caption) }
                            Text(inv.stateWords).font(.caption.weight(.semibold)).foregroundStyle(Theme.tint)
                                .accessibilityIdentifier("invitationState-\(inv.invitationId)")
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("invitation-\(inv.title ?? "")")
                        if inv.state != "cancelled" {
                            HStack {
                                answerButton(inv, "accepted", "Yes")
                                answerButton(inv, "tentative", "Maybe")
                                answerButton(inv, "declined", "No")
                                if working == inv.invitationId { ProgressView() }
                            }
                        }
                    }
                    .hearthRow()
                }
            }
            .hearthList()
            .navigationTitle("Invitations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Toggle("Answered too", isOn: $showAll).toggleStyle(.button).accessibilityIdentifier("invitationsAll")
                }
            }
            .task(id: showAll) { await load() }
            .refreshable { await load() }
            .alert("No calendar yet", isPresented: Binding(get: { needsCalendar != nil }, set: { if !$0 { needsCalendar = nil } }), presenting: needsCalendar) { pending in
                Button("Make a calendar") { Task { await makeCalendarAndAnswer(pending.0, pending.1) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Yes and Maybe put the event in one of your calendars, and you have none. Make one called Calendar and answer?") }
        }
    }

    private func answerButton(_ inv: CalInvitation, _ answer: String, _ title: LocalizedStringKey) -> some View {
        let chosen = inv.state == answer
        return Button { Task { await self.answer(inv, answer) } } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(chosen ? Theme.accent : nil)
        .disabled(working != nil)
        .accessibilityIdentifier("answer-\(answer)-\(inv.invitationId)")
    }

    private func load() async {
        if !loaded, !showAll, let c = model.cache.get(Self.cacheKey, as: [CalInvitation].self) { items = c.value }
        guard let api = model.api else { return }
        do {
            let l = try await api.calendarInvitations(all: showAll)
            items = l.items; error = nil
            if !showAll { model.cache.put(Self.cacheKey, l.items); cm.invitationsWaiting = l.waiting ?? l.items.filter { $0.state == "new" }.count }
        } catch { if let m = shownMessage(error) { self.error = m } }
        loaded = true
    }

    private func answer(_ inv: CalInvitation, _ answer: String) async {
        guard let api = model.api else { return }
        working = inv.invitationId; defer { working = nil }
        do {
            let r = try await api.calendarInvitationAnswer(id: inv.invitationId, answer: answer)
            if let i = items.firstIndex(where: { $0.id == inv.id }) { items[i].state = r.state ?? answer; items[i].calendar = r.calendar; items[i].file = r.file }
            error = nil
            cm.tick += 1
            await load()
        } catch let e as APIError where e.status == 404 && e.message.lowercased().hasPrefix("no calendar yet") {
            // hearthd 0.120.0 answers so for an account without a calendar (0.120.1 makes one by itself)
            needsCalendar = (inv, answer)
        } catch { self.error = shownMessage(error) }
    }

    private func makeCalendarAndAnswer(_ inv: CalInvitation, _ a: String) async {
        guard let api = model.api else { return }
        do {
            _ = try await api.calendarCreate(name: String(localized: "Calendar"))
            await cm.loadCalendars(model)
            await answer(inv, a)
        } catch { self.error = shownMessage(error) }
    }
}

/// The account's calendars: rename, recolour, delete (asked first: the calendar and every event in it go for good).
struct CalendarsManageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let cm: CalendarModel
    @State private var editing: CalendarInfo?

    var body: some View {
        NavigationStack {
            List {
                ForEach(cm.calendars) { c in
                    Button { editing = c } label: {
                        HStack {
                            Circle().fill(cm.color(of: c.slug)).frame(width: 14, height: 14)
                            Text(c.title).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("manageCalendar-\(c.title)")
                }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Calendars")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing, onDismiss: { Task { await cm.loadCalendars(model); cm.tick += 1 } }) { CalendarEditor(calendar: $0, cm: cm) }
        }
    }
}

struct CalendarEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let calendar: CalendarInfo
    let cm: CalendarModel
    @State private var name = ""
    @State private var color = ""
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var started = false

    static let palette = ["#4a5d6e", "#1e88e5", "#43a047", "#fb8c00", "#e53935", "#8e24aa", "#00897b", "#6d4c41"]

    var body: some View {
        NavigationStack {
            Form {
                if let error { Section { ErrorLine(message: error).accessibilityIdentifier("calendarEditError") }.hearthRow() }
                Section("Name") { TextField("Name", text: $name).accessibilityIdentifier("calendarNameField") }.hearthRow()
                Section("Colour") {
                    HStack(spacing: 10) {
                        ForEach(Self.palette, id: \.self) { hex in
                            Button { color = hex } label: {
                                Circle().fill(Color(hex: hex) ?? .gray).frame(width: 30, height: 30)
                                    .overlay(Circle().stroke(Color.primary, lineWidth: color.lowercased() == hex ? 3 : 0))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hex)
                            .accessibilityIdentifier("colour-\(hex)")
                        }
                    }
                }
                .hearthRow()
                if model.index.abilities.isEmpty || model.index.canChangeCalendars {
                    Section {
                        Button("Delete calendar", role: .destructive) { confirmDelete = true }.accessibilityIdentifier("deleteCalendar")
                    } footer: { Text("The calendar and every event in it are deleted for good: the suite keeps no trash. Guests of your invitations in it are told the events are off.") }
                    .hearthRow()
                }
            }
            .hearthList()
            .navigationTitle(calendar.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("saveCalendar")
                }
            }
            .alert("Delete \(calendar.title) and every event in it, for good?", isPresented: $confirmDelete) {
                Button("Delete for good", role: .destructive) { Task { await remove() } }.accessibilityIdentifier("confirmDeleteCalendar")
                Button("Cancel", role: .cancel) {}
            }
            .onAppear {
                guard !started else { return }
                started = true
                name = calendar.title; color = calendar.color?.lowercased() ?? ""
            }
        }
    }

    private func save() async {
        guard let api = model.api else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        let newName = n == calendar.title ? nil : n
        let newColor = color.isEmpty || color == calendar.color?.lowercased() ? nil : color
        guard newName != nil || newColor != nil else { dismiss(); return }
        do { _ = try await api.calendarChange(slug: calendar.slug, name: newName, color: newColor); dismiss() }
        catch { self.error = shownMessage(error) }
    }

    private func remove() async {
        guard let api = model.api else { return }
        do { try await api.calendarRemove(slug: calendar.slug); dismiss() }
        catch { self.error = shownMessage(error) }
    }
}
