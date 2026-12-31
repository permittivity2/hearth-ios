import SwiftUI
import HearthAPI
import HearthCache

/// Contacts: the whole address book from the device's copy at once, then the suite's answer; a search box that
/// filters as one types, Favorites first, a letter per section with an index down the side, a label filter, the
/// trash. An iPad shows the card beside the list.
struct ContactsRoot: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var editing: ContactEditTarget?

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                NavigationSplitView {
                    ContactsList(selection: $selection, editing: $editing)
                } detail: {
                    if let selection {
                        ContactDetail(uid: selection, editing: $editing, gone: { self.selection = nil }).id(selection)
                    } else {
                        EmptyState(systemImage: "person.crop.circle", text: "No contact selected")
                    }
                }
            } else {
                MoreAwareStack {
                    ContactsList(selection: nil, editing: $editing)
                        .navigationDestination(for: String.self) { uid in ContactDetail(uid: uid, editing: $editing, gone: nil) }
                }
            }
        }
        .tint(Theme.tint)
        .sheet(item: $editing) { target in
            ContactEditor(original: target.original) { uid in
                if UIDevice.current.userInterfaceIdiom == .pad { selection = uid }
            }
        }
    }
}

struct ContactEditTarget: Identifiable {
    let id = UUID()
    let original: Contact?
}

struct ContactsList: View {
    @Environment(AppModel.self) private var model
    /// The iPad's split view selects; an iPhone's stack pushes (a List with a selection would select, not push).
    var selection: Binding<String?>?
    @Binding var editing: ContactEditTarget?
    @State private var server: [Contact] = []
    @State private var updated: Date?
    @State private var error: String?
    @State private var query = ""
    @State private var filter: ContactsFilter = .all
    @State private var labels: [ContactLabel] = []
    @State private var showTrash = false
    @State private var loading = false
    @State private var reload: Task<Void, Never>?
    @State private var showPhoneImport = false
    /// The retired "On this phone only" list: its cards, offered once for the Hearth address book.
    @State private var leftOnPhone: [LocalContact] = []
    @State private var askLeftOnPhone = false
    @State private var uploadLeftOnPhone = false

    private var sync: ContactsSync { ContactsSync.shared }
    private var queue: ContactsQueue { ContactsQueue(cache: model.cache) }

    var body: some View {
        let _ = sync.tick
        let ops = queue.ops
        let all = ContactsQueue.overlay(ops, on: server)
        let shown = visible(all)
        let favorites = (query.isEmpty && filter == .all) ? shown.filter(\.starred) : []
        let sections = Dictionary(grouping: shown, by: \.indexLetter)
        let letters = sections.keys.sorted { ($0 == "#" ? "~" : $0) < ($1 == "#" ? "~" : $1) }
        ScrollViewReader { proxy in
            Group {
                if let selection {
                    List(selection: selection) { rows(ops: ops, shown: shown, favorites: favorites, sections: sections, letters: letters) }
                } else {
                    List { rows(ops: ops, shown: shown, favorites: favorites, sections: sections, letters: letters) }
                }
            }
            .hearthList()
            .accessibilityIdentifier("contactsList")
            .overlay(alignment: .trailing) {
                if letters.count > 3 && query.isEmpty {
                    SectionIndex(letters: (favorites.isEmpty ? [] : ["★"]) + letters) { l in
                        // to the section's first row (a header's id is not found in every list style, an iPad's sidebar list among them)
                        let target = l == "★" ? favorites.first.map { "fav-\($0.uid)" } : sections[l]?.sorted { $0.sortKey < $1.sortKey }.first?.uid
                        if let target { withAnimation(nil) { proxy.scrollTo(target, anchor: .top) } }
                    }
                    .padding(.trailing, 2)
                }
            }
        }
        .navigationTitle(filter.title)
        .titleWithInvites(filter.title, enabled: model.active?.invites != nil)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search contacts")
        .refreshable { await load() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Show", selection: $filter) {
                        Text("All contacts").tag(ContactsFilter.all)
                        Label("Favorites", systemImage: "star").tag(ContactsFilter.favorites)
                        ForEach(labelNames(all), id: \.self) { Label($0, systemImage: "tag").tag(ContactsFilter.label($0)) }
                    }
                    Divider()
                    Button { showTrash = true } label: { Label("Trash", systemImage: "trash") }
                        .accessibilityIdentifier("contactsTrashButton")
                    if canImport {
                        Button { showPhoneImport = true } label: { Label(PhoneContactsWords.action, systemImage: "square.and.arrow.down.on.square") }
                            .accessibilityIdentifier("phoneImportMenu")
                    }
                } label: {
                    Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter")
                .accessibilityIdentifier("contactsFilterMenu")
            }
            if model.index.abilities.isEmpty || model.index.canEditContacts {
                ToolbarItem(placement: .primaryAction) {
                    Button { editing = ContactEditTarget(original: nil) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New contact")
                        .accessibilityIdentifier("newContactButton")
                }
            }
        }
        .sheet(isPresented: $showTrash) { ContactsTrashView() }
        .sheet(isPresented: $showPhoneImport) { PhoneImportView { Task { await load() } } }
        // the review closed, uploaded or not: the app's copy goes (the phone's own contacts stay; the import reads them again)
        .sheet(isPresented: $uploadLeftOnPhone, onDismiss: forgetLeftOnPhone) {
            PhoneImportView(preset: leftOnPhone.map(\.asPhoneCard), onChange: { Task { await load() } }, uploaded: forgetLeftOnPhone)
        }
        .alert(leftOnPhone.count == 1 ? "Upload the contact kept on this phone to Hearth?" : "Upload the \(leftOnPhone.count) contacts kept on this phone to Hearth?",
               isPresented: $askLeftOnPhone) {
            Button("Review and upload") { uploadLeftOnPhone = true }
            Button("Remove them from the app", role: .destructive) { forgetLeftOnPhone() }
        } message: {
            Text("The \"On this phone only\" list is gone: contacts now live in your Hearth address book. \(PhoneContactsWords.promise) Either way the app's copy on this phone is removed (the phone's own contacts stay as they are).")
        }
        .onAppear(perform: offerLeftOnPhone)
        .task(id: "\(model.refreshTick)-\(model.active?.id ?? "")") { await load() }
        .onChange(of: sync.tick) { _, _ in
            if let c = model.cache.get(ContactsQueue.listKey, as: [Contact].self) { server = c.value }
            // a change was sent (or queued): the suite's list again, so a name changed there shows here
            reload?.cancel()
            reload = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { await reloadQuietly() } }
        }
    }

    @ViewBuilder private func rows(ops: [ContactOp], shown: [Contact], favorites: [Contact], sections: [String: [Contact]], letters: [String]) -> some View {
                statusRows(ops: ops)
                if shown.isEmpty && !loading {
                    EmptyState(systemImage: "person.crop.circle", text: query.isEmpty ? (filter == .all ? "No contacts yet" : "No contacts here") : "Nothing found")
                        .listRowBackground(Color.clear)
                }
                if !favorites.isEmpty {
                    Section { ForEach(favorites.map { ("fav-\($0.uid)", $0) }, id: \.0) { row($0.1, favorite: true) } } header: { Text("Favorites") }
                }
                ForEach(letters, id: \.self) { letter in
                    Section {
                        ForEach(sections[letter]!.sorted { $0.sortKey < $1.sortKey }) { row($0) }
                    } header: { Text(letter) }
                }
                if canImport && query.isEmpty {
                    Section {
                        Button { showPhoneImport = true } label: { Label(PhoneContactsWords.action, systemImage: "square.and.arrow.down.on.square") }
                            .accessibilityIdentifier("phoneImportRow")
                    } footer: { Text(PhoneContactsWords.promise) }
                    .hearthRow()
                }
    }

    private var canImport: Bool { model.index.abilities.isEmpty || model.index.has("contacts-import") }

    /// Once per account: the cards of the retired "On this phone only" list, to upload (after the preview) or remove.
    private func offerLeftOnPhone() {
        guard let id = model.active?.id else { return }
        leftOnPhone = LocalContactsStore(account: id).load()
        if !leftOnPhone.isEmpty && !UserDefaults.standard.bool(forKey: "leftOnPhoneAsked:\(id)") {
            UserDefaults.standard.set(true, forKey: "leftOnPhoneAsked:\(id)")
            askLeftOnPhone = true
        }
    }

    private func forgetLeftOnPhone() {
        guard let id = model.active?.id else { return }
        LocalContactsStore(account: id).removeAll()
        leftOnPhone = []
    }

    @ViewBuilder private func statusRows(ops: [ContactOp]) -> some View {
        let waiting = ops.filter { !$0.refused }
        let refused = ops.filter(\.refused)
        if updated != nil || error != nil || !waiting.isEmpty || !refused.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                CacheAgeLine(updated: updated, offline: error != nil)
                if let error { ErrorLine(message: error) }
                if !waiting.isEmpty {
                    Label(waiting.count == 1 ? String(localized: "1 change waits to be sent") : String(localized: "\(waiting.count) changes wait to be sent"),
                          systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                        .accessibilityIdentifier("contactsWaiting")
                }
                ForEach(refused) { op in
                    VStack(alignment: .leading, spacing: 4) {
                        ErrorLine(message: op.lastError ?? String(localized: "The suite refused a change."))
                        HStack {
                            Button("Send again") { ContactsQueue(cache: model.cache).retry(op.id); sync.tick += 1; Task { if let a = model.active { await sync.flush(a) } } }
                            Button("Discard", role: .destructive) { ContactsQueue(cache: model.cache).discard(op.id); sync.tick += 1 }
                        }
                        .buttonStyle(.borderless).font(.footnote)
                    }
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    private func row(_ c: Contact, favorite: Bool = false) -> some View {
        NavigationLink(value: c.uid) {
            HStack(spacing: 12) {
                Initials(name: c.displayName)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.displayName).font(.body.weight(.semibold)).lineLimit(1)
                    if let sub = subtitle(c) { Text(sub).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if c.starred && !favorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow).accessibilityLabel("Favorite") }
                if c.uid.hasPrefix("local-") { Image(systemName: "icloud.slash").font(.caption).foregroundStyle(Theme.secondaryText).accessibilityLabel("Not sent yet") }
            }
            .contentShape(Rectangle())
        }
        .tag(c.uid)
        .hearthRow()
        .accessibilityIdentifier("contact-\(c.displayName)")
        .swipeActions(edge: .leading) {
            Button { star(c, !c.starred) } label: { Label(c.starred ? "Unfavorite" : "Favorite", systemImage: c.starred ? "star.slash" : "star") }.tint(.yellow)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { delete(c) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func subtitle(_ c: Contact) -> String? {
        let parts = [c.org, c.allEmails.first?.value, c.allTels.first?.value].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.first
    }

    private func visible(_ all: [Contact]) -> [Contact] {
        var list = all
        switch filter {
        case .all: break
        case .favorites: list = list.filter(\.starred)
        case .label(let l): list = list.filter { ($0.labels ?? []).contains { $0.caseInsensitiveCompare(l) == .orderedSame } }
        }
        if !query.isEmpty { list = list.filter { $0.matches(query) } }
        return list
    }

    private func labelNames(_ all: [Contact]) -> [String] {
        var names = Set(labels.map(\.name))
        for c in all { for l in c.labels ?? [] { names.insert(l) } }
        names.remove("Starred")
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func load() async {
        if let c = model.cache.get(ContactsQueue.listKey, as: [Contact].self) { server = c.value; updated = c.updated }
        if labels.isEmpty, let l = model.cache.get(ContactsQueue.labelsKey, as: [ContactLabel].self) { labels = l.value }
        guard let api = model.api, let ctx = model.active else { return }
        loading = server.isEmpty
        defer { loading = false }
        await sync.flush(ctx)
        do {
            let fresh = try await api.contactsAll()
            // a round that sent something meanwhile: the answer may predate it; the overlay keeps what still waits
            server = fresh; updated = Date(); error = nil
            model.cache.put(ContactsQueue.listKey, fresh)
            if let l = try? await api.contactLabels() { labels = l; model.cache.put(ContactsQueue.labelsKey, l) }
        } catch { self.error = shownMessage(error) }
    }

    private func star(_ c: Contact, _ on: Bool) {
        guard let ctx = model.active else { return }
        Task {
            let out = await sync.submit(ContactOp(kind: on ? .star : .unstar, uid: c.uid), in: ctx)
            if let r = out.refused { error = r }
            if !out.waiting { await reloadQuietly() }
        }
    }

    private func delete(_ c: Contact) {
        guard let ctx = model.active else { return }
        Task {
            let out = await sync.submit(ContactOp(kind: .delete, uid: c.uid), in: ctx)
            if let r = out.refused { error = r }
            if !out.waiting { await reloadQuietly() }
        }
    }

    private func reloadQuietly() async {
        guard let api = model.api, let fresh = try? await api.contactsAll() else { return }
        server = fresh; updated = Date(); model.cache.put(ContactsQueue.listKey, fresh)
    }
}

enum ContactsFilter: Hashable {
    case all, favorites, label(String)
    var title: String {
        switch self {
        case .all: String(localized: "Contacts")
        case .favorites: String(localized: "Favorites")
        case .label(let l): l
        }
    }
}

/// The letters down the side: a tap or a drag along them jumps to that section.
struct SectionIndex: View {
    let letters: [String]
    let pick: (String) -> Void
    @State private var last: String?

    var body: some View {
        let rowHeight: CGFloat = 15
        VStack(spacing: 0) {
            ForEach(letters, id: \.self) { l in
                Button { pick(l) } label: {
                    Text(l)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tint)
                        .frame(width: 18, height: rowHeight)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l)
                .accessibilityIdentifier("index-\(l)")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { v in
            let i = Int((v.location.y - 4) / rowHeight)
            guard letters.indices.contains(i), letters[i] != last else { return }
            last = letters[i]
            pick(letters[i])
        }.onEnded { _ in last = nil })
    }
}

/// The trash: cards deleted here, on the page or on a phone, kept for the suite's days; Restore puts one back.
struct ContactsTrashView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var items: [Contact] = []
    @State private var days: Int?
    @State private var error: String?
    @State private var loaded = false
    @State private var confirmEmpty = false
    @State private var confirmDestroy: Contact?
    @State private var notice: String?

    private var canPurge: Bool { model.index.abilities.isEmpty || model.index.canEmptyContactsTrash }

    var body: some View {
        NavigationStack {
            List {
                if let error { ErrorLine(message: error).listRowBackground(Color.clear) }
                if confirmEmpty {
                    // asked at the top of the list, in words, with the two answers beside it
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Delete all \(items.count) contacts in the trash for good? They cannot be brought back.")
                        HStack {
                            Button("Keep them") { confirmEmpty = false }.buttonStyle(.bordered).accessibilityIdentifier("keepTrash")
                            Button("Empty the trash", role: .destructive) { confirmEmpty = false; Task { await emptyTrash() } }
                                .buttonStyle(.borderedProminent).tint(Theme.danger).accessibilityIdentifier("confirmEmptyTrash")
                        }
                    }
                    .hearthRow()
                }
                if let notice { Text(notice).font(.footnote).foregroundStyle(Theme.secondaryText).listRowBackground(Color.clear).accessibilityIdentifier("trashNotice") }
                if loaded && items.isEmpty { EmptyState(systemImage: "trash", text: "The trash is empty").listRowBackground(Color.clear) }
                ForEach(items) { c in
                    HStack {
                        Initials(name: c.displayName, size: 30)
                        VStack(alignment: .leading) {
                            Text(c.displayName).font(.body.weight(.semibold))
                            if let t = c.trashed, !t.isEmpty { Text("Deleted \(HearthDate.short(t))").font(.caption).foregroundStyle(Theme.secondaryText) }
                        }
                        Spacer()
                        if confirmDestroy?.uid == c.uid {
                            // asked in the row itself: the question and its answer stay with the card
                            Button("Keep") { confirmDestroy = nil }.buttonStyle(.borderless).accessibilityIdentifier("keep-\(c.displayName)")
                            Button("Delete for good", role: .destructive) { confirmDestroy = nil; Task { await destroy(c) } }
                                .buttonStyle(.borderless).foregroundStyle(Theme.danger).accessibilityIdentifier("confirmDestroy")
                        } else {
                            Button("Restore") { restore(c) }.buttonStyle(.borderless).accessibilityIdentifier("restore-\(c.displayName)")
                            if canPurge {
                                Button { confirmDestroy = c } label: { Image(systemName: "trash.slash") }
                                    .buttonStyle(.borderless).foregroundStyle(Theme.danger)
                                    .accessibilityLabel("Delete \(c.displayName) for good").accessibilityIdentifier("destroy-\(c.displayName)")
                            }
                        }
                    }
                    .hearthRow()
                    .swipeActions {
                        if canPurge { Button("Delete for good", role: .destructive) { confirmDestroy = c } }
                    }
                }
            }
            .hearthList()
            .navigationTitle("Trash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if canPurge && !items.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Empty", role: .destructive) { confirmEmpty = true }.accessibilityIdentifier("emptyTrashButton")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let days { Text("Contacts stay in the trash for \(days) days.").font(.footnote).foregroundStyle(Theme.secondaryText).padding(8) }
            }
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        if !loaded, let c = model.cache.get("contacts:trash", as: [Contact].self) { items = c.value }
        guard let api = model.api else { return }
        do { let t = try await api.contactsTrash(); items = t.items; days = t.days; error = nil; model.cache.put("contacts:trash", t.items) }
        catch { self.error = shownMessage(error) }
        loaded = true
    }

    private func emptyTrash() async {
        guard let api = model.api else { return }
        do {
            let r = try await api.contactsEmptyTrash()
            notice = r.failedCount > 0 ? String(localized: "\(r.deletedCount) deleted for good; \(r.failedCount) could not be.") : String(localized: "\(r.deletedCount) deleted for good.")
            error = nil
            await load()
        } catch { self.error = shownMessage(error) }
    }

    private func destroy(_ c: Contact) async {
        guard let api = model.api else { return }
        notice = String(localized: "Deleting \(c.displayName)…")
        do {
            try await api.contactDestroy(uid: c.uid)
            items.removeAll { $0.uid == c.uid }
            notice = String(localized: "\(c.displayName) deleted for good."); error = nil
            model.cache.put("contacts:trash", items)
        } catch { self.error = shownMessage(error) }
    }

    private func restore(_ c: Contact) {
        guard let ctx = model.active else { return }
        Task {
            let out = await ContactsSync.shared.submit(ContactOp(kind: .restore, uid: c.uid), in: ctx)
            if let r = out.refused { error = r; return }
            items.removeAll { $0.uid == c.uid }
            if !out.waiting, let api = model.api, let fresh = try? await api.contactsAll() {
                model.cache.put(ContactsQueue.listKey, fresh)
                ContactsSync.shared.tick += 1
            }
        }
    }
}
