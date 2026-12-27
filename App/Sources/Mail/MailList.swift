import SwiftUI
import HearthAPI
import HearthCache

/// The headers of one folder, newest first: the device's copy at once, then the suite's answer; older pages on
/// demand; search across folders (the suite's `search`, else the folder's own); swipe to trash, flag, mark read.
struct MailList: View {
    @Environment(AppModel.self) private var model
    let mailbox: String
    let folders: [Mailbox]
    @Binding var selection: MailSelection?
    @Binding var compose: ComposeDraft?

    @State private var items: [MailHeader] = []
    @State private var next: Int64?
    @State private var updated: Date?
    @State private var error: String?
    @State private var loading = false
    @State private var query = ""
    @State private var results: [SearchResult]?
    @State private var searchNote: String?
    @State private var showOutbox = false

    struct SearchResult: Identifiable, Hashable {
        let mailbox: String; let uid: Int64; let title: String; let snippet: String?; let when: String?
        var id: String { "\(mailbox)/\(uid)" }
    }

    private var isDrafts: Bool { folders.first { $0.name == mailbox }?.role == "drafts" || mailbox == "Drafts" }

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            // an iPhone pushes on tap (the rows are buttons); an iPad's split view selects
            if sizeClass == .compact { List { rows } } else { List(selection: $selection) { rows } }
        }
        .hearthList()
        .accessibilityIdentifier("mailList")
        .navigationTitle(mailbox)
        .searchable(text: $query, prompt: "Search mail")
        .onSubmit(of: .search) { Task { await search() } }
        .onChange(of: query) { _, q in if q.isEmpty { results = nil; searchNote = nil } }
        .refreshable { await load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { compose = ComposeDraft() } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("Write a message")
                    .accessibilityIdentifier("composeButton")
            }
        }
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
    }

    @ViewBuilder private var rows: some View {
            if model.outboxCount > 0 {
                Button { showOutbox = true } label: {
                    Label("\(model.outboxCount) waiting in the outbox", systemImage: "tray.and.arrow.up")
                }
                .hearthRow()
                .accessibilityIdentifier("outboxBanner")
            }
            if updated != nil || error != nil {
                VStack(alignment: .leading, spacing: 4) {
                    CacheAgeLine(updated: updated, offline: error != nil)
                    if let error { ErrorLine(message: error) }
                }
                .listRowBackground(Color.clear)
            }
            if let results {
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
                    EmptyState(systemImage: "envelope", text: "Nothing in \(mailbox)").listRowBackground(Color.clear)
                }
                ForEach(items) { h in
                    Button { selection = MailSelection(mailbox: mailbox, uid: h.uid) } label: { MailRow(header: h).contentShape(Rectangle()) }
                        .foregroundStyle(.primary)
                        .tag(MailSelection(mailbox: mailbox, uid: h.uid))
                        .hearthRow()
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { Task { await trash(h) } } label: { Label("Trash", systemImage: "trash") }
                        }
                        .swipeActions(edge: .leading) {
                            Button { Task { await toggleSeen(h) } } label: {
                                Label(h.isSeen ? "Unread" : "Read", systemImage: h.isSeen ? "envelope.badge" : "envelope.open")
                            }.tint(Theme.accent)
                            Button { Task { await toggleFlag(h) } } label: { Label("Flag", systemImage: "flag") }.tint(.orange)
                        }
                        .contextMenu {
                            if isDrafts {
                                Button("Edit draft", systemImage: "square.and.pencil") { Task { await openDraft(h) } }
                            }
                        }
                }
                if next != nil {
                    Button("Older messages") { Task { await loadOlder() } }.hearthRow()
                }
            }
    }

    private func load() async {
        if items.isEmpty, let cached = model.cache.get(Cache.mailKey(mailbox), as: MailPage.self) {
            items = cached.value.items; next = cached.value.next; updated = cached.updated
        }
        guard let api = model.api else { return }
        loading = true
        defer { loading = false }
        do {
            let page = isDrafts && model.index.hasDrafts ? try await api.drafts() : try await api.mailList(mailbox: mailbox)
            items = page.items; next = page.next; updated = Date(); error = nil
            model.cache.put(Cache.mailKey(mailbox), page)
        } catch {
            self.error = userMessage(error)
        }
        model.refreshOutboxCount()
    }

    private func loadOlder() async {
        guard let api = model.api, let before = next else { return }
        do {
            let page = try await api.mailList(mailbox: mailbox, before: before)
            items += page.items; next = page.next
        } catch { self.error = userMessage(error) }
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
        } catch { self.error = userMessage(error) }
    }

    private func trash(_ h: MailHeader) async {
        guard let api = model.api else { return }
        do {
            try await api.mailDelete(uid: h.uid, mailbox: mailbox)
            items.removeAll { $0.uid == h.uid }
        } catch { self.error = userMessage(error) }
    }

    private func toggleSeen(_ h: MailHeader) async {
        guard let api = model.api else { return }
        do {
            try await api.mailFlag(uid: h.uid, mailbox: mailbox, seen: !h.isSeen)
            update(h.uid) { $0.flags = MailFlags(seen: !h.isSeen, flagged: h.isFlagged) }
        } catch { self.error = userMessage(error) }
    }

    private func toggleFlag(_ h: MailHeader) async {
        guard let api = model.api else { return }
        do {
            try await api.mailFlag(uid: h.uid, mailbox: mailbox, flagged: !h.isFlagged)
            update(h.uid) { $0.flags = MailFlags(seen: h.isSeen, flagged: !h.isFlagged) }
        } catch { self.error = userMessage(error) }
    }

    private func update(_ uid: Int64, _ f: (inout MailHeader) -> Void) {
        if let i = items.firstIndex(where: { $0.uid == uid }) { f(&items[i]) }
    }

    private func openDraft(_ h: MailHeader) async {
        guard let api = model.api else { return }
        do {
            let m = try await api.mailRead(uid: h.uid, mailbox: mailbox)
            compose = ComposeDraft(to: m.to ?? "", cc: m.cc ?? "", bcc: m.bcc ?? h.bcc ?? "", subject: m.subject ?? "", body: m.text ?? "", inReplyTo: m.inReplyTo, draftUid: h.uid)
        } catch { self.error = userMessage(error) }
    }
}

struct MailRow: View {
    let header: MailHeader
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(header.isSeen ? Color.clear : Theme.tint).frame(width: 8, height: 8).padding(.top, 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(Addresses.displayName(header.from ?? header.to)).font(.body.weight(header.isSeen ? .regular : .semibold)).lineLimit(1)
                    Spacer()
                    if header.hasAttachments { Image(systemName: "paperclip").foregroundStyle(Theme.secondaryText).accessibilityLabel("Has attachments") }
                    if header.isFlagged { Image(systemName: "flag.fill").foregroundStyle(.orange).accessibilityLabel("Flagged") }
                    Text(HearthDate.short(header.date)).font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Text(header.subject?.isEmpty == false ? header.subject! : String(localized: "(no subject)"))
                    .font(.subheadline).foregroundStyle(header.isSeen ? Theme.secondaryText : .primary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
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
