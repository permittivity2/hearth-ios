import SwiftUI
import HearthAPI
import HearthCache

/// The headers of one folder, newest first: the device's copy at once, then the suite's answer; older pages on
/// demand; search across folders (the suite's `search`, else the folder's own). Swipe right asks "Archive?"; swipe
/// left trashes, marks read or unread, flags. Select (or a long press, Select) picks several: read, unread, archive,
/// delete. Every change shows at once (`MailStore.swift`).
struct MailList: View {
    @Environment(AppModel.self) private var model
    let mailbox: String
    let folders: [Mailbox]
    @Binding var selection: MailSelection?
    @Binding var compose: ComposeDraft?
    /// The iPad's split view: the list column is too narrow beside Select and Write for the account control, so it
    /// heads the list there.
    var inSplit = false

    @State private var updated: Date?
    @State private var error: String?
    @State private var loading = false
    @State private var query = ""
    @State private var results: [SearchResult]?
    @State private var searchNote: String?
    @State private var showOutbox = false
    @State private var editing = false
    @State private var picked = Set<Int64>()

    struct SearchResult: Identifiable, Hashable {
        let mailbox: String; let uid: Int64; let title: String; let snippet: String?; let when: String?
        var id: String { "\(mailbox)/\(uid)" }
    }

    private var allItems: [MailHeader] { model.mail.items(mailbox) }
    /// What the list shows: every message, or the unread ones only (All | Unread beside the age line; the API's
    /// mail-list has no unread filter, so the copy on the device is filtered -- the pages already read).
    private var items: [MailHeader] {
        guard unreadOnly else { return allItems }
        // the suite's unread ones (mail-list unseen=1, hearthd 0.122.0), each as the device now knows it (read here
        // since: gone from the filter at once); an older suite: the copy on the device filtered
        if let server = serverUnread {
            let local = Dictionary(allItems.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            return server.map { local[$0.uid] ?? $0 }.filter { !$0.isSeen && !gone.contains($0.uid) }
        }
        return allItems.filter { !$0.isSeen }
    }
    @State private var unreadOnly = false
    /// The suite's answer to `unseen=1` while Unread is on (nil: not asked, or a suite without it).
    @State private var serverUnread: [MailHeader]?
    @State private var serverUnreadNext: Int64?
    /// Messages moved away or deleted here while Unread shows the suite's list.
    @State private var gone = Set<Int64>()
    /// Long press: a calendar entry from the message, a note opened in the editor (`MailToEvent`, `MailToNote`).
    @State private var eventFill: EventFill?
    @State private var longPressError: String?
    struct EventFill: Identifiable { let id = UUID(); let prefill: EventPrefill }
    private var filterKey: String { "mailFilter:\(model.active?.id ?? "-"):\(mailbox)" }
    private var next: Int64? { unreadOnly && serverUnread != nil ? serverUnreadNext : model.mail.pages[mailbox]?.next }
    private var isDrafts: Bool { folders.first { $0.name == mailbox }?.role == "drafts" || mailbox == "Drafts" }

    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The list's width; the window's until measured, so the account label has its final length at the first layout
    /// (a label that grows after it pushes Select and Write into an overflow menu that stays).
    @State private var width: CGFloat = AccountSwitcher.windowWidth

    /// The room the account control has: the column's width less the margins, the button on its left (the folders,
    /// or the iPad's sidebar button) and the buttons on the right (Select and Write, or Select all and Done).
    private var switcherWidth: CGFloat {
        // sized for Select and Write even while the list is empty, so the label does not grow and push them into an overflow
        let trailing: CGFloat = editing ? 190 : 128
        return max(width - 16 - 44 - 28 - 12 - trailing - 16 - 24, 56)
    }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if editing {
                    List(selection: $picked) { rows }.environment(\.editMode, .constant(.active))
                } else if sizeClass == .compact {
                    // an iPhone pushes on tap (the rows are buttons); an iPad's split view selects
                    List { rows }
                } else {
                    List(selection: $selection) { rows }
                }
            }
            // a message an Undo put back: the list shows it
            .onChange(of: model.mailReveal) { _, r in
                guard let r, r.mailbox == mailbox else { return }
                model.mailReveal = nil
                gone.remove(r.uid)
                withAnimation { proxy.scrollTo(r.uid, anchor: .center) }
            }
        }
        .hearthList()
        .accessibilityIdentifier("mailList")
        .navigationTitle(editing ? String(localized: "\(picked.count) selected") : mailbox)
        .searchable(text: $query, prompt: "Search mail")
        .onSubmit(of: .search) { Task { await search() } }
        .onChange(of: query) { _, q in if q.isEmpty { results = nil; searchNote = nil } }
        .refreshable { await load() }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .toolbar {
            // the active account, beside the folder button (`AccountSwitcher`)
            // (an iPad's list column is too narrow beside Select and Write: there it heads the list instead)
            if !inSplit {
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .topBarLeading) { AccountSwitcher(maxWidth: switcherWidth) }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarLeading) { AccountSwitcher(maxWidth: switcherWidth) }
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if editing {
                    Button(picked.count == items.count && !items.isEmpty ? "Select none" : "Select all") {
                        picked = picked.count == items.count ? [] : Set(items.map(\.uid))
                    }
                    .accessibilityIdentifier("selectAllButton")
                    Button("Done") { stopEditing() }.bold().accessibilityIdentifier("doneSelectingButton")
                } else {
                    if results == nil && !items.isEmpty {
                        Button("Select") { editing = true; picked = []; model.mailBar = nil }.accessibilityIdentifier("selectButton")
                    }
                    Button { compose = ComposeDraft() } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("Write a message")
                        .accessibilityIdentifier("composeButton")
                }
            }
        }
        .safeAreaInset(edge: .bottom) { if editing { actionBar } }
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .task(id: model.refreshTick) { await load() }
        .onChange(of: selection) { _, sel in
            // a draft opens in the editor
            if let sel, isDrafts, sel.mailbox == mailbox, let h = items.first(where: { $0.uid == sel.uid }) {
                selection = nil
                Task { await openDraft(h) }
            }
        }
        .sheet(isPresented: $showOutbox) { OutboxView() }
        .sheet(item: $eventFill, onDismiss: { model.forgetSuggestions(); Task { await model.loadMailSuggestions() } }) { f in MailEventSheet(prefill: f.prefill) }
    }

    /// The selection's actions, over the tab bar.
    private var actionBar: some View {
        HStack {
            bulk("Read", "envelope.open", id: "bulkRead") { await model.setSeen(true, uids: $0, in: mailbox) }
            bulk("Unread", "envelope.badge", id: "bulkUnread") { await model.setSeen(false, uids: $0, in: mailbox) }
            if !isArchive { bulk("Archive", "archivebox", id: "bulkArchive") { leaving($0); await model.archive(uids: $0, from: mailbox) } }
            bulk("Delete", "trash", id: "bulkDelete", role: .destructive) { leaving($0); await model.delete(uids: $0, from: mailbox) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func bulk(_ title: LocalizedStringKey, _ icon: String, id: String, role: ButtonRole? = nil, _ run: @escaping ([Int64]) async -> Void) -> some View {
        Button(role: role) {
            let uids = items.map(\.uid).filter { picked.contains($0) }
            stopEditing()
            Task { await run(uids) }
        } label: {
            VStack(spacing: 3) { Image(systemName: icon).font(.title3); Text(title).font(.caption) }.frame(maxWidth: .infinity)
        }
        .disabled(picked.isEmpty)
        .accessibilityIdentifier(id)
    }

    private var isArchive: Bool { mailbox == model.mail.archiveFolder }
    /// The Trash itself: a delete there is for good.
    private var isTrash: Bool { model.mail.trashFolder(from: mailbox) == nil }

    /// A message shown beside the list (an iPad) that leaves the list is no longer shown.
    private func leaving(_ uids: [Int64]) {
        gone.formUnion(uids)
        if let sel = selection, sel.mailbox == mailbox, uids.contains(sel.uid) { selection = nil }
    }

    private func stopEditing() { editing = false; picked = [] }

    /// INBOX shows the invite box under its title (other screens fold it beside theirs).
    private var isInbox: Bool { mailbox.uppercased() == "INBOX" || folders.first { $0.name == mailbox }?.role == "inbox" }

    @ViewBuilder private var rows: some View {
            if isInbox && !editing && results == nil && model.active?.invites != nil {
                InviteField()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
            }
            if inSplit && !editing {
                AccountSwitcher(maxWidth: max(width - 48, 56))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
            }
            if model.outboxCount > 0 && !editing {
                Button { showOutbox = true } label: {
                    Label("\(model.outboxCount) waiting in the outbox", systemImage: "tray.and.arrow.up")
                }
                .hearthRow()
                .accessibilityIdentifier("outboxBanner")
            }
            if let notice = model.mailNotice {
                HStack(alignment: .top) {
                    ErrorLine(message: notice)
                    Spacer()
                    Button { model.mailNotice = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(Theme.secondaryText).accessibilityLabel("Dismiss")
                }
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("mailNotice")
            }
            if !editing && results == nil {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        if updated != nil || error != nil { CacheAgeLine(updated: updated, offline: error != nil) }
                        Spacer(minLength: 8)
                        Picker("Show", selection: Binding(get: { unreadOnly }, set: { unreadOnly = $0; UserDefaults.standard.set($0, forKey: filterKey); Task { await loadUnread() } })) {
                            Text("All").tag(false)
                            Text("Unread").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .accessibilityIdentifier("mailFilter")
                    }
                    if let error { ErrorLine(message: error) }
                }
                .listRowBackground(Color.clear)
                .onAppear { unreadOnly = UserDefaults.standard.bool(forKey: filterKey) }
                .onChange(of: filterKey) { _, k in unreadOnly = UserDefaults.standard.bool(forKey: k) }
            } else if (updated != nil || error != nil) && !editing {
                VStack(alignment: .leading, spacing: 4) {
                    CacheAgeLine(updated: updated, offline: error != nil)
                    if let error { ErrorLine(message: error) }
                }
                .listRowBackground(Color.clear)
            }
            if let results, !editing {
                if let searchNote { Text(searchNote).font(.footnote).foregroundStyle(Theme.secondaryText).listRowBackground(Color.clear) }
                if results.isEmpty { EmptyState(systemImage: "magnifyingglass", text: "Nothing found").listRowBackground(Color.clear) }
                ForEach(results) { r in
                    Button { selection = MailSelection(mailbox: r.mailbox, uid: r.uid) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.title).font(.body.weight(.semibold)).lineLimit(1)
                        if let s = r.snippet { Text(s).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2) }
                        Text("\(r.mailbox) · \(HearthDate.short(r.when))").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                    .tag(MailSelection(mailbox: r.mailbox, uid: r.uid))
                    .hearthRow()
                }
            } else {
                if items.isEmpty && !loading && error == nil {
                    EmptyState(systemImage: "envelope", text: unreadOnly && !allItems.isEmpty ? "No unread mail in \(mailbox)" : "Nothing in \(mailbox)").listRowBackground(Color.clear)
                        .accessibilityIdentifier("mailEmpty")
                }
                ForEach(items) { h in
                    if editing {
                        MailRow(header: h).tag(h.uid).hearthRow()
                    } else {
                        row(h)
                    }
                }
                if next != nil && !editing {
                    Button("Older messages") { Task { await loadOlder() } }.hearthRow()
                }
            }
    }

    private func row(_ h: MailHeader) -> some View {
        Button { selection = MailSelection(mailbox: mailbox, uid: h.uid) } label: { MailRow(header: h).contentShape(Rectangle()) }
            .foregroundStyle(.primary)
            .tag(MailSelection(mailbox: mailbox, uid: h.uid))
            .hearthRow()
            // the person's swipe actions (Settings > Mail > Swipe actions; right = Archive, left = Trash by default):
            // the revealed button acts on a tap, a full swipe acts at once; a move says so with Undo (`MailBar`)
            // (in the Trash a trash is for good: only a tap on "Delete for good" does it, never a full swipe)
            .swipeActions(edge: .leading, allowsFullSwipe: !(isTrash && model.swipeRight == .trash)) { swipeButton(model.swipeRight, h, edge: "right") }
            .swipeActions(edge: .trailing, allowsFullSwipe: !(isTrash && model.swipeLeft == .trash)) { swipeButton(model.swipeLeft, h, edge: "left") }
            .contextMenu {
                Button("Select", systemImage: "checkmark.circle") { editing = true; picked = [h.uid]; model.mailBar = nil }
                if isDrafts {
                    Button("Edit draft", systemImage: "square.and.pencil") { Task { await openDraft(h) } }
                }
                Button(h.isSeen ? "Mark unread" : "Mark read", systemImage: h.isSeen ? "envelope.badge" : "envelope.open") {
                    Task { await model.setSeen(!h.isSeen, uids: [h.uid], in: mailbox) }
                }
                Button(h.isFlagged ? "Unflag" : "Flag", systemImage: h.isFlagged ? "flag.slash" : "flag") { Task { await toggleFlag(h) } }
                if !isArchive {
                    Button("Archive", systemImage: "archivebox") { leaving([h.uid]); Task { await model.archive(uids: [h.uid], from: mailbox) } }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { leaving([h.uid]); Task { await model.delete(uids: [h.uid], from: mailbox) } }
                if model.index.has("notes-create") || model.index.abilities.isEmpty {
                    Divider()
                    Button("Add to Notes", systemImage: "note.text.badge.plus") { Task { await addToNotes(h, edit: false) } }
                        .accessibilityIdentifier("addToNotes")
                    Button("Add to Notes and edit", systemImage: "square.and.pencil") { Task { await addToNotes(h, edit: true) } }
                        .accessibilityIdentifier("addToNotesEdit")
                }
                if model.index.canEditCalendar || model.index.hasCalendarSuggestions {
                    if model.knownSuggestion(uid: h.uid, mailbox: mailbox) != nil {
                        Button("Edit calendar entry", systemImage: "calendar.badge.checkmark") { Task { await calendarEntry(h) } }
                            .accessibilityIdentifier("editCalendarEntry")
                    } else if model.index.canEditCalendar {
                        Button("Create calendar entry", systemImage: "calendar.badge.plus") { Task { await calendarEntry(h) } }
                            .accessibilityIdentifier("createCalendarEntry")
                    }
                }
            }
    }

    /// The one button a swipe reveals (`SwipeAction`); none for Nothing, nor Archive inside the archive folder.
    @ViewBuilder private func swipeButton(_ action: SwipeAction, _ h: MailHeader, edge: String) -> some View {
        if action.applies(inArchive: isArchive) {
            switch action {
            case .archive:
                Button { perform(.archive, h) } label: { Label("Archive", systemImage: "archivebox") }
                    .tint(.green)
                    .accessibilityIdentifier("archiveConfirm")
            case .trash:
                Button(role: .destructive) { perform(.trash, h) } label: {
                    if isTrash { Label("Delete for good", systemImage: "trash.slash") } else { Label("Trash", systemImage: "trash") }
                }
                .tint(.red)
                .accessibilityIdentifier("swipeTrash")
            case .readUnread:
                Button { perform(.readUnread, h) } label: {
                    Label(h.isSeen ? "Unread" : "Read", systemImage: h.isSeen ? "envelope.badge" : "envelope.open")
                }
                .tint(Theme.accent)
                .accessibilityIdentifier("swipeRead")
            case .flag:
                Button { perform(.flag, h) } label: { Label(h.isFlagged ? "Unflag" : "Flag", systemImage: h.isFlagged ? "flag.slash" : "flag") }
                    .tint(.orange)
                    .accessibilityIdentifier("swipeFlag")
            case .none:
                EmptyView()
            }
        }
    }

    private func perform(_ action: SwipeAction, _ h: MailHeader) {
        switch action {
        case .archive: leaving([h.uid]); Task { await model.archive(uids: [h.uid], from: mailbox) }
        case .trash: leaving([h.uid]); Task { await model.delete(uids: [h.uid], from: mailbox) }
        case .readUnread: Task { await model.setSeen(!h.isSeen, uids: [h.uid], in: mailbox) }
        case .flag: Task { await toggleFlag(h) }
        case .none: break
        }
    }

    /// The message whole (the copy on the device, else the suite's, not marked read).
    private func message(_ h: MailHeader) async throws -> MailMessage {
        if let c = model.cache.get(Cache.messageKey(mailbox, h.uid), as: MailMessage.self), c.value.text != nil { return c.value }
        guard let api = model.api else { throw APIError(status: 0, message: String(localized: "not signed in")) }
        return try await api.mailRead(uid: h.uid, mailbox: mailbox)
    }

    /// Add to Notes: a note of the message (`MailToNote`); "and edit" opens Notes on it in the editor (a tab switch).
    private func addToNotes(_ h: MailHeader, edit: Bool) async {
        guard let api = model.api else { return }
        do {
            let m = try await message(h)
            let note = try await api.noteCreate(title: MailToNote.title(m), body: MailToNote.body(m, mailbox: mailbox))
            if edit { model.openNote(note, edit: true) } else { model.showToast(String(localized: "Added to Notes: \(MailToNote.title(m))")) }
        } catch { model.mailNotice = shownMessage(error) }
    }

    /// The calendar entry of a message: the AI's suggestion for it when there is one (Edit calendar entry, saved
    /// with save-suggestion), else a new event filled in by rules (no AI); nothing is saved before Save.
    private func calendarEntry(_ h: MailHeader) async {
        do {
            let m = try await message(h)
            if let s = await model.suggestion(for: m, uid: h.uid, mailbox: mailbox) {
                eventFill = EventFill(prefill: MailToEvent.fromSuggestion(s, message: m))
            } else {
                eventFill = EventFill(prefill: MailToEvent.byRules(m))
            }
        } catch { model.mailNotice = shownMessage(error) }
    }

    /// Unread with a suite that answers `unseen=1`: its unread ones of the folder.
    private func loadUnread() async {
        guard unreadOnly, model.index.mailListUnseen, !isDrafts, let api = model.api else { serverUnread = nil; return }
        do {
            let page = try await api.mailList(mailbox: mailbox, unseen: true)
            serverUnread = page.items; serverUnreadNext = page.next; gone = []
        } catch { /* the copy on the device stands in */ }
    }

    private func load() async {
        if let at = model.cachedPage(mailbox), updated == nil { updated = at }
        guard let api = model.api else { return }
        loading = true
        defer { loading = false }
        let asked = Date()
        do {
            let page = isDrafts && model.index.hasDrafts ? try await api.drafts() : try await api.mailList(mailbox: mailbox)
            model.keep(page: page, for: mailbox, askedAt: asked)
            updated = Date(); error = nil
        } catch {
            self.error = shownMessage(error)
        }
        if unreadOnly || UserDefaults.standard.bool(forKey: filterKey) { unreadOnly = true; await loadUnread() }
        await model.loadMailSuggestions()
        model.refreshOutboxCount()
    }

    private func loadOlder() async {
        guard let api = model.api, let before = next else { return }
        if unreadOnly, serverUnread != nil {
            do {
                let page = try await api.mailList(mailbox: mailbox, unseen: true, before: before)
                serverUnread? += page.items; serverUnreadNext = page.next
            } catch { self.error = shownMessage(error) }
            return
        }
        do {
            let page = try await api.mailList(mailbox: mailbox, before: before)
            model.appendOlder(page, for: mailbox)
        } catch { self.error = shownMessage(error) }
    }

    /// The suite's one box over everything, narrowed to mail; a suite whose search has no mail source falls back
    /// to the folder's own search (`mail-list q=`).
    private func search() async {
        guard let api = model.api, !query.isEmpty else { return }
        error = nil
        if model.index.hasSearch {
            do {
                let answer = try await api.search(query, in: ["mail"])
                if let mail = answer.results?["mail"], mail.error == nil {
                    results = (mail.hits ?? []).compactMap { hit in
                        guard let t = hit.mailTarget else { return nil }
                        return SearchResult(mailbox: t.mailbox, uid: t.uid, title: hit.title ?? "", snippet: hit.snippet, when: hit.when)
                    }
                    searchNote = mail.note
                    return
                }
            } catch { /* fall back below */ }
        }
        do {
            let page = try await api.mailList(mailbox: mailbox, q: query)
            results = page.items.map { SearchResult(mailbox: mailbox, uid: $0.uid, title: $0.subject ?? "", snippet: Addresses.displayName($0.from), when: $0.date) }
            searchNote = String(localized: "Searched \(mailbox) only.")
        } catch { self.error = shownMessage(error) }
    }

    private func toggleFlag(_ h: MailHeader) async {
        guard let api = model.api else { return }
        do {
            try await api.mailFlag(uid: h.uid, mailbox: mailbox, flagged: !h.isFlagged)
            if let i = model.mail.pages[mailbox]?.items.firstIndex(where: { $0.uid == h.uid }) {
                model.mail.pages[mailbox]?.items[i].flags = MailFlags(seen: h.isSeen, flagged: !h.isFlagged)
            }
        } catch { self.error = shownMessage(error) }
    }

    private func openDraft(_ h: MailHeader) async {
        guard let api = model.api else { return }
        do {
            let m = try await api.mailRead(uid: h.uid, mailbox: mailbox)
            compose = ComposeDraft(to: m.to ?? "", cc: m.cc ?? "", bcc: m.bcc ?? h.bcc ?? "", subject: m.subject ?? "", body: m.text ?? "", inReplyTo: m.inReplyTo, draftUid: h.uid,
                                   from: m.fromAddress ?? Addresses.address(m.from), fromChosen: (m.fromAddress ?? m.from) != nil)
        } catch { self.error = shownMessage(error) }
    }
}

struct MailRow: View {
    let header: MailHeader
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // unread: a dot on the left and the sender and subject in bold; read: no dot, regular weight
            Circle().fill(header.isSeen ? Color.clear : Theme.unread).frame(width: 10, height: 10).padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(Addresses.displayName(header.from ?? header.to)).font(.body.weight(header.isSeen ? .regular : .bold)).lineLimit(1)
                    Spacer()
                    if header.hasAttachments { Image(systemName: "paperclip").foregroundStyle(Theme.secondaryText).accessibilityLabel("Has attachments") }
                    if header.isFlagged { Image(systemName: "flag.fill").foregroundStyle(.orange).accessibilityLabel("Flagged") }
                    Text(HearthDate.short(header.date)).font(.caption).foregroundStyle(header.isSeen ? Theme.secondaryText : Theme.tint)
                }
                Text(header.subject?.isEmpty == false ? header.subject! : String(localized: "(no subject)"))
                    .font(.subheadline.weight(header.isSeen ? .regular : .semibold))
                    .foregroundStyle(header.isSeen ? Theme.secondaryText : .primary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(header.isSeen ? "" : String(localized: "unread"))
        .accessibilityIdentifier("mailRow-\(header.subject ?? "")")
    }
}

struct OutboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tick = 0

    var body: some View {
        NavigationStack {
            List {
                let box = model.cache.outbox()
                if box.isEmpty { EmptyState(systemImage: "tray", text: "The outbox is empty").listRowBackground(Color.clear) }
                ForEach(box, id: \.id) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.subject.isEmpty ? String(localized: "(no subject)") : m.subject).font(.body.weight(.semibold))
                        Text(m.to.joined(separator: ", ")).font(.subheadline).foregroundStyle(Theme.secondaryText)
                        if let e = m.lastError { ErrorLine(message: e) }
                        if m.refused { Text("The suite refused it; it is not sent again.").font(.caption).foregroundStyle(Theme.secondaryText) }
                    }
                    .hearthRow()
                    .swipeActions { Button("Discard", role: .destructive) { model.cache.removeFromOutbox(m); model.refreshOutboxCount(); tick += 1 } }
                }
            }
            .id(tick)
            .hearthList()
            .navigationTitle("Outbox")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Send now") { Task { await model.flushOutbox(); tick += 1 } }.accessibilityIdentifier("outboxSendNow")
                }
            }
        }
    }
}
