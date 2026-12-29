import SwiftUI
import QuickLook
import HearthAPI

/// The suite's one search box (`search`): mail, notes, files, calendar and contacts -- whatever the suite runs --
/// asked live, one section per source. A message, a note, a drive item, a contact or an event opens in the app (an
/// event or a contact in the browser where the suite lists no calendar or contacts abilities).
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @State private var answer: SearchAnswer?
    @State private var error: String?
    @State private var searching = false
    @State private var source = "all"
    @State private var path = NavigationPath()
    @State private var compose: ComposeDraft?
    @State private var editingNote: NoteEdit?
    @State private var preview: URL?
    @State private var busy: String?
    @State private var editingContact: ContactEditTarget?
    @State private var editingEvent: EventEditTarget?
    @State private var searchCalendar = CalendarModel()

    enum Destination: Hashable {
        case mail(String, Int64)
        case note(Int64)
        case folder(Int64, String)
        case contact(String)
        case event(EventRef)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let busy { HStack { ProgressView(); Text(busy).font(.footnote) }.hearthRow() }
                if let error { ErrorLine(message: error).listRowBackground(Color.clear) }
                if let answer {
                    let names = sourceNames(answer)
                    // the sources that found something: a segmented row while it fits, a menu past four
                    let found = names.filter { !(answer.results?[$0]?.hits ?? []).isEmpty }
                    if found.count > 1 {
                        Group {
                            if found.count <= 3 {
                                Picker("Where", selection: $source) {
                                    Text("All").tag("all")
                                    ForEach(found, id: \.self) { Text(Self.title(of: $0)).tag($0) }
                                }
                                .pickerStyle(.segmented)
                            } else {
                                Picker("Show", selection: $source) {
                                    Text("All").tag("all")
                                    ForEach(found, id: \.self) { Text(Self.title(of: $0)).tag($0) }
                                }
                                .pickerStyle(.menu)
                            }
                        }
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("searchSourcePicker")
                    }
                    let shown = names.filter { source == "all" || $0 == source }
                    if shown.allSatisfy({ (answer.results?[$0]?.hits ?? []).isEmpty && answer.results?[$0]?.error == nil }) {
                        EmptyState(systemImage: "magnifyingglass", text: "Nothing found").listRowBackground(Color.clear)
                    }
                    ForEach(shown, id: \.self) { name in
                        if let r = answer.results?[name], !(r.hits ?? []).isEmpty || r.error != nil {
                            Section {
                                if let e = r.error { ErrorLine(message: e) }
                                ForEach(Array((r.hits ?? []).enumerated()), id: \.offset) { _, hit in
                                    Button { open(hit) } label: { SearchHitRow(hit: hit) }
                                        .foregroundStyle(.primary)
                                        .hearthRow()
                                }
                            } header: {
                                Text("\(Self.title(of: name)) · \(r.total ?? Int64(r.hits?.count ?? 0))\(r.more ? "+" : "")")
                            }
                        }
                    }
                } else if !searching {
                    EmptyState(systemImage: "magnifyingglass", text: "Search your mail, notes, files, calendar and contacts").listRowBackground(Color.clear)
                }
            }
            .hearthList()
            .accessibilityIdentifier("searchList")
            .overlay { if searching { ProgressView() } }
            .navigationTitle("Search")
            .titleWithInvites(String(localized: "Search"), enabled: model.active?.invites != nil)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search everything")
            .onSubmit(of: .search) { Task { await search() } }
            .navigationDestination(for: Destination.self) { d in
                switch d {
                case .mail(let box, let uid):
                    MessageView(mailbox: box, uid: uid, folders: model.mail.folders, compose: $compose) { if !path.isEmpty { path.removeLast() } }
                case .note(let id):
                    NoteDetail(id: id, editing: $editingNote)
                case .folder(let id, let name):
                    DriveFolder(folderId: id, title: name)
                case .contact(let uid):
                    ContactDetail(uid: uid, editing: $editingContact, gone: nil)
                case .event(let ref):
                    EventDetail(ref: ref, cm: searchCalendar, editing: $editingEvent)
                }
            }
        }
        .tint(Theme.tint)
        .sheet(item: $compose) { ComposeView(draft: $0) }
        .sheet(item: $editingNote) { NoteEditor(edit: $0) }
        .quickLookPreview($preview)
        .sheet(item: $editingContact) { ContactEditor(original: $0.original) { _ in } }
        .sheet(item: $editingEvent, onDismiss: { searchCalendar.tick += 1 }) { EventEditor(target: $0, cm: searchCalendar) }
    }

    private func sourceNames(_ a: SearchAnswer) -> [String] {
        let order = ["mail", "notes", "files", "calendar", "contacts"]
        let names = a.sources ?? Array((a.results ?? [:]).keys)
        return names.sorted { (order.firstIndex(of: $0) ?? 9, $0) < (order.firstIndex(of: $1) ?? 9, $1) }
    }

    static func title(of source: String) -> String {
        switch source {
        case "mail": String(localized: "Mail")
        case "notes": String(localized: "Notes")
        case "files": String(localized: "Files")
        case "calendar": String(localized: "Calendar")
        case "contacts": String(localized: "Contacts")
        default: source.capitalized
        }
    }

    private func search() async {
        guard let api = model.api else { return }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true
        defer { searching = false }
        do { answer = try await api.search(q); error = nil; source = "all" }
        catch { self.error = shownMessage(error) }
    }

    private func open(_ hit: SearchHit) {
        switch hit.target {
        case .mail(let box, let uid): path.append(Destination.mail(box, uid))
        case .note(let id): path.append(Destination.note(id))
        case .folder(let id): path.append(Destination.folder(id, hit.title ?? ""))
        case .file(let id): Task { await openFile(id: id, name: hit.title ?? "file") }
        case .contact(let uid):
            if model.index.hasContacts { path.append(Destination.contact(uid)) } else if let u = hit.url.flatMap(URL.init(string:)) { openURL(u) }
        case .event(let cal, let file):
            if model.index.hasCalendar {
                Task { await searchCalendar.loadCalendars(model) }
                path.append(Destination.event(EventRef(calendar: cal, file: file)))
            } else if let u = hit.url.flatMap(URL.init(string:)) { openURL(u) }
        case .web(let url): openURL(url)
        case .none: break
        }
    }

    private func openFile(id: Int64, name: String) async {
        guard let api = model.api else { return }
        busy = String(localized: "Downloading \(name)")
        defer { busy = nil }
        let dest = Files.downloads.appendingPathComponent(Files.safeName(name))
        do { _ = try await api.driveDownload(id: id, to: dest); preview = dest }
        catch { self.error = shownMessage(error) }
    }
}

struct SearchHitRow: View {
    let hit: SearchHit
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.tint).frame(width: 24).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(hit.title ?? "").font(.body.weight(.semibold)).lineLimit(1)
                if let s = hit.plainSnippet, !s.isEmpty { Text(s).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2) }
                if let w = hit.when, !w.isEmpty { Text(w).font(.caption).foregroundStyle(Theme.secondaryText) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("searchHit-\(hit.title ?? "")")
    }
    private var icon: String {
        switch hit.kind {
        case "mail": "envelope"
        case "note": "note.text"
        case "file": "doc"
        case "folder": "folder"
        case "event": "calendar"
        case "contact": "person.crop.circle"
        default: "magnifyingglass"
        }
    }
}
