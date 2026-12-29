import SwiftUI
import HearthAPI
import HearthCache

// Settings' own screens (0.7.0): the order of the tabs, the blocked addresses, the identities and the AI approvals --
// in the app, over the API, never a browser.

// MARK: tab order

/// The tabs in the person's order, per account on this device: drag them (Edit) or move one up or down. The first
/// four sit in the bar (an iPad: beside Search), the rest under More; the app opens on Mail whatever the order.
struct TabOrderView: View {
    @Environment(AppModel.self) private var model
    @State private var order: [String] = []
    @State private var changed = false

    private var account: String { model.active?.id ?? "-" }

    var body: some View {
        List {
            Section {
                Button("Back to the standard order") { TabOrder.reset(account: account); load(); changed = true }
                    .accessibilityIdentifier("tabOrderReset")
            } footer: { Text("Search, Mail, Chat, Calendar, Drive, Contacts, Notes, then Settings.") }
            .hearthRow()
            Section {
                ForEach(Array(order.enumerated()), id: \.element) { i, id in
                    HStack(spacing: 12) {
                        Image(systemName: TabCatalog.icon(id)).foregroundStyle(Theme.tint).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(TabCatalog.title(id))
                            Text(place(i, id)).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        Button { move(id, -1) } label: { Image(systemName: "arrow.up") }
                            .buttonStyle(.borderless).disabled(i == 0)
                            .accessibilityLabel("Move \(Text(TabCatalog.title(id))) up").accessibilityIdentifier("tabUp-\(id)")
                        Button { move(id, 1) } label: { Image(systemName: "arrow.down") }
                            .buttonStyle(.borderless).disabled(i == order.count - 1)
                            .accessibilityLabel("Move \(Text(TabCatalog.title(id))) down").accessibilityIdentifier("tabDown-\(id)")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("tabRow-\(id)")
                }
                .onMove { from, to in order.move(fromOffsets: from, toOffset: to); save() }
            } footer: {
                Text(UIDevice.current.userInterfaceIdiom == .pad
                     ? "The first four show in the bar beside Search; the rest under More. The bar changes when you go back. Kept for this account on this device. The app always opens on Mail."
                     : "The first four show in the bar; the rest under More. The bar changes when you go back. Kept for this account on this device. The app always opens on Mail.")
            }
            .hearthRow()
        }
        .hearthList()
        .navigationTitle("Tab order")
        .toolbar { EditButton() }
        .onAppear(perform: load)
        // the bar takes the new order on the way back (rebuilt at once, an older iOS closed this screen under the finger)
        .onDisappear { if changed { changed = false; model.tabOrderTick += 1 } }
    }

    private func place(_ i: Int, _ id: String) -> String {
        if UIDevice.current.userInterfaceIdiom == .pad {
            if id == "search" { return String(localized: "the search icon at the bar's end") }
            let plain = order.filter { $0 != "search" }
            return (plain.firstIndex(of: id) ?? 0) < 4 ? String(localized: "in the bar") : String(localized: "under More")
        }
        return i < 4 ? String(localized: "in the bar") : String(localized: "under More")
    }

    private func load() { order = TabOrder.load(account: account, available: TabCatalog.available(model.index)) }
    private func move(_ id: String, _ step: Int) { order = TabOrder.move(order, id, by: step); save() }
    private func save() { TabOrder.save(order, account: account); changed = true }
}

// MARK: blocked addresses

/// The addresses of the account that refuse mail, newest block first, each with why ("blocked ... from a message's
/// link"); search, block one more, unblock one.
struct BlockedAddressesView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [BlockedAddress] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var newAddress = ""
    @State private var error: String?
    @State private var notice: String?
    @State private var working = false
    @State private var confirmUnblock: BlockedAddress?

    static let cacheKey = "blocks"

    var body: some View {
        let shown = query.isEmpty ? items : items.filter { $0.address.lowercased().contains(query.lowercased()) || ($0.why ?? "").lowercased().contains(query.lowercased()) }
        List {
            Section {
                HStack {
                    TextField("an address of yours", text: $newAddress)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("blockField")
                    Button("Block") { Task { await block() } }
                        .disabled(working || !ReplyFrom.looksLikeAddress(newAddress.trimmingCharacters(in: .whitespaces)))
                        .accessibilityIdentifier("blockButton")
                }
                if let notice { Text(notice).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("blockNotice") }
                if let error { ErrorLine(message: error).accessibilityIdentifier("blockError") }
            } header: { Text("Block an address") } footer: {
                Text("A masked address of yours (anything at your own domain), an alias or an address your catch-all takes. Mail to a blocked address is refused at the door. Your own address cannot be blocked.")
            }
            .hearthRow()
            Section {
                if loaded && shown.isEmpty {
                    Text(query.isEmpty ? "No address is blocked." : "None matches.").foregroundStyle(Theme.secondaryText)
                }
                ForEach(shown) { b in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(b.address).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                            if let why = b.why, !why.isEmpty { Text(why).font(.caption).foregroundStyle(Theme.secondaryText) }
                        }
                        Spacer()
                        Button("Unblock") { confirmUnblock = b }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("unblock-\(b.address.lowercased())")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("blocked-\(b.address.lowercased())")
                }
            } header: { Text(loaded ? "Blocked (\(items.count))" : "Blocked") }
            .hearthRow()
        }
        .hearthList()
        .navigationTitle("Blocked addresses")
        .searchable(text: $query, prompt: "Search blocked addresses")
        .refreshable { await load() }
        .task { await load() }
        .alert("Let mail to \(confirmUnblock?.address ?? "") through again?", isPresented: Binding(get: { confirmUnblock != nil }, set: { if !$0 { confirmUnblock = nil } }), presenting: confirmUnblock) { item in
            Button("Unblock") { Task { await unblock(item) } }.accessibilityIdentifier("confirmUnblock")
            Button("Cancel", role: .cancel) {}
        }
    }

    private func load() async {
        if !loaded, let c = model.cache.get(Self.cacheKey, as: [BlockedAddress].self) { items = c.value }
        guard let api = model.api else { return }
        do {
            let l = try await api.blockedList()
            items = l.items; error = nil
            model.cache.put(Self.cacheKey, l.items)
        } catch { if let m = shownMessage(error) { self.error = m } }
        loaded = true
    }

    private func block() async {
        guard let api = model.api else { return }
        let a = newAddress.trimmingCharacters(in: .whitespaces)
        working = true; defer { working = false }
        do {
            let r = try await api.blockAddress(a)
            notice = r.how == "already" ? String(localized: "\(a) was blocked already.") : String(localized: "\(a) is blocked: mail to it is refused from now on.")
            error = nil; newAddress = ""
            await load()
        } catch { self.error = shownMessage(error); notice = nil }
    }

    private func unblock(_ b: BlockedAddress) async {
        guard let api = model.api else { return }
        do {
            try await api.unblockAddress(b.address)
            items.removeAll { $0.id == b.id }
            notice = String(localized: "\(b.address) takes mail again."); error = nil
            await load()
        } catch { self.error = shownMessage(error) }
    }
}

// MARK: identities

/// Every identity -- each From line with its name, organization, reply-to, Bcc and signature, as the webmail keeps
/// them -- a hundred at a time as the list scrolls (an account may have well over a thousand), searched by the suite.
struct IdentitiesView: View {
    @Environment(AppModel.self) private var model
    @State private var rows: [IdentityRow] = []
    @State private var total: Int?
    @State private var next: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""
    @State private var editing: IdentityEditTarget?
    @State private var searchTask: Task<Void, Never>?
    @State private var reloadOnReturn = false

    var body: some View {
        List {
            if let error { ErrorLine(message: error).listRowBackground(Color.clear) }
            Section {
                ForEach(rows) { r in
                    NavigationLink { IdentityEditor(target: IdentityEditTarget(row: r), pushed: true) { Task { await reload() } } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.email).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                let sub = [r.name, r.organization].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                                if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                            }
                            Spacer()
                            if r.isDefault { Text("Default").font(.caption.weight(.semibold)).foregroundStyle(Theme.tint) }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("identity-\(r.email.lowercased())")
                    .onAppear { if r.id == rows.last?.id, next != nil { Task { await page() } } }
                }
                if loading { HStack { Spacer(); ProgressView(); Spacer() } }
            } header: {
                if let total { Text(total == 1 ? "1 identity" : "\(total) identities").accessibilityIdentifier("identitiesTotal") }
            } footer: {
                Text("The same identities the webmail and the account page show. A new message starts from the default one.")
            }
            .hearthRow()
        }
        .hearthList()
        .navigationTitle("Identities")
        .searchable(text: $query, prompt: "Search identities")
        .onChange(of: query) { _, _ in
            searchTask?.cancel()
            searchTask = Task { try? await Task.sleep(for: .milliseconds(350)); if !Task.isCancelled { await reload() } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = IdentityEditTarget(row: nil) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add an identity").accessibilityIdentifier("addIdentityButton")
            }
        }
        .sheet(item: $editing, onDismiss: { Task { await reload() } }) { IdentityEditor(target: $0) }
        .onAppear { if reloadOnReturn { reloadOnReturn = false; Task { await reload() } } }
        .refreshable { await reload() }
        .task { if rows.isEmpty { await reload() } }
    }

    private func reload() async {
        next = 0; rows = []; total = nil
        await page()
    }

    private func page() async {
        guard let api = model.api, let offset = next, !loading else { return }
        loading = true; defer { loading = false }
        do {
            let p = try await api.identityList(q: query, limit: 100, offset: offset)
            let have = Set(rows.map(\.id))
            rows += p.items.filter { !have.contains($0.id) }
            total = p.total; next = p.next; error = nil
        } catch { if let m = shownMessage(error) { self.error = m }; next = nil }
    }
}

struct IdentityEditTarget: Identifiable {
    let id = UUID()
    let row: IdentityRow?
}

/// One identity: the address, the name on the From line, the organization, where replies go, a Bcc of every message,
/// the signature, default or not. Only what changed is sent; the suite's refusal shows as it says it. Delete asks
/// first; the default one cannot go (the suite says so).
struct IdentityEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: IdentityEditTarget
    /// Pushed in the list's own stack (an identity opened from the list), not a sheet of its own.
    var pushed = false
    var onDone: (() -> Void)? = nil
    @State private var email = ""
    @State private var name = ""
    @State private var organization = ""
    @State private var replyTo = ""
    @State private var bcc = ""
    @State private var signature = ""
    @State private var isDefault = false
    @State private var error: String?
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var started = false
    @State private var deleteError: String?

    var body: some View {
        if pushed { form } else { NavigationStack { form } }
    }

    private var form: some View {
            Form {
                if let error { Section { ErrorLine(message: error).accessibilityIdentifier("identityError") }.hearthRow() }
                Section {
                    TextField("Address", text: $email)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("identityEmail")
                    TextField("Name", text: $name).accessibilityIdentifier("identityName")
                    TextField("Organization", text: $organization).accessibilityIdentifier("identityOrganization")
                } footer: {
                    if target.row == nil, let rule = model.active?.identities?.rule { Text(rule.prefix(1).uppercased() + rule.dropFirst() + ".") }
                }
                .hearthRow()
                Section {
                    TextField("Reply-to", text: $replyTo)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("identityReplyTo")
                    TextField("Bcc", text: $bcc)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("identityBcc")
                } footer: { Text("Reply-to: where replies go. Bcc: a copy of every message from this identity. Several addresses with commas; empty for none.") }
                .hearthRow()
                Section("Signature") {
                    TextEditor(text: $signature).frame(minHeight: 90).accessibilityIdentifier("identitySignature")
                    if target.row?.htmlSignature == true {
                        Text("This signature is HTML (set in the webmail); it is shown as written.").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                .hearthRow()
                Section {
                    Toggle("Default identity", isOn: $isDefault)
                        .disabled(target.row?.isDefault == true)
                        .accessibilityIdentifier("identityDefault")
                } footer: {
                    Text(target.row?.isDefault == true ? "This is the default: make another identity the default to change it." : "A new message starts from the default identity.")
                }
                .hearthRow()
                if target.row != nil {
                    Section {
                        Button("Delete identity", role: .destructive) { confirmDelete = true }.accessibilityIdentifier("deleteIdentity")
                        // the suite's refusal where the button is (the top of a long form may be out of sight)
                        if let deleteError { ErrorLine(message: deleteError).accessibilityIdentifier("identityError") }
                    } footer: { Text("The address stays yours to send from; only this From line with its name and signature goes, and the suite does not fill it in again.") }
                    .hearthRow()
                }
            }
            .hearthList()
            .navigationTitle(target.row == nil ? "New identity" : "Identity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("cancelIdentity") }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || email.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("saveIdentity")
                }
            }
            .alert("Delete the identity \(target.row?.email ?? "")?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { Task { await delete() } }.accessibilityIdentifier("confirmDeleteIdentity")
                Button("Cancel", role: .cancel) {}
            }
            .onAppear(perform: begin)
    }

    private func begin() {
        guard !started else { return }
        started = true
        if let r = target.row {
            email = r.email; name = r.name ?? ""; organization = r.organization ?? ""; replyTo = r.replyTo ?? ""
            bcc = r.bcc ?? ""; signature = r.signature ?? ""; isDefault = r.isDefault
        } else {
            name = model.account?.displayName ?? ""
        }
    }

    private func save() async {
        guard let api = model.api else { return }
        saving = true; defer { saving = false }
        let input = IdentityInput.changes(from: target.row, email: email, name: name, organization: organization,
                                          replyTo: replyTo, bcc: bcc, signature: signature, isDefault: isDefault)
        do {
            if let r = target.row {
                if input != IdentityInput() { _ = try await api.identityUpdate(id: r.id, input) }
            } else {
                _ = try await api.identityCreate(input)
            }
            onDone?()
            dismiss()
        } catch { self.error = shownMessage(error) }
    }

    private func delete() async {
        guard let api = model.api, let r = target.row else { return }
        do { try await api.identityDelete(id: r.id); onDone?(); dismiss() }
        catch { deleteError = shownMessage(error) }
    }
}

// MARK: AI approvals

/// Every use of the suite's AI that needs the person's agreement, with what it sends and to whom (the full notice),
/// agreed or not; Agree sends the sha of the words shown, Withdraw stops it. A use the suite does not offer says why.
struct AIApprovalsView: View {
    @Environment(AppModel.self) private var model
    @State private var list: AIConsentList?
    @State private var error: String?
    @State private var reading: AIConsent?
    @State private var confirmWithdraw: AIConsent?

    static let cacheKey = "ai:consents"

    var body: some View {
        List {
            if let error { ErrorLine(message: error).listRowBackground(Color.clear).accessibilityIdentifier("aiError") }
            if let list {
                if !list.suiteHasAI {
                    Text(AIConsent.unavailableWords(suiteHasAI: false)).foregroundStyle(Theme.secondaryText).hearthRow()
                }
                ForEach(list.items) { c in
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            if let w = c.what { Text(w).font(.subheadline) }
                            Text(status(c, suiteHasAI: list.suiteHasAI)).font(.caption)
                                .foregroundStyle(c.inForce ? Theme.tint : Theme.secondaryText)
                                .accessibilityIdentifier("aiStatus-\(c.use)")
                        }
                        if c.available {
                            if c.inForce {
                                Button("Read what is sent") { reading = c }.accessibilityIdentifier("aiRead-\(c.use)")
                                Button("Withdraw", role: .destructive) { confirmWithdraw = c }.accessibilityIdentifier("aiWithdraw-\(c.use)")
                            } else {
                                Button(c.stale ? "Read the new words and agree" : "Read and agree") { reading = c }
                                    .accessibilityIdentifier("aiAgree-\(c.use)")
                            }
                        }
                    } header: { Text(c.name ?? c.use) }
                    .hearthRow()
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .hearthList()
        .navigationTitle("AI approvals")
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $reading) { c in AINoticeSheet(consent: c) { await agree(c) } }
        .alert("Withdraw from \(confirmWithdraw?.name ?? "")? Nothing more is sent for it; what was sent is not recalled.", isPresented: Binding(get: { confirmWithdraw != nil }, set: { if !$0 { confirmWithdraw = nil } }), presenting: confirmWithdraw) { item in
            Button("Withdraw", role: .destructive) { Task { await withdraw(item) } }.accessibilityIdentifier("confirmWithdraw")
            Button("Cancel", role: .cancel) {}
        }
    }

    private func status(_ c: AIConsent, suiteHasAI: Bool) -> String {
        if !c.available { return AIConsent.unavailableWords(suiteHasAI: suiteHasAI) }
        if c.agreed && c.stale { return String(localized: "The words changed since you agreed: read them again to use it.") }
        if c.agreed { return c.agreedAt.map { String(localized: "Agreed \(HearthDate.short($0))") } ?? String(localized: "Agreed") }
        return String(localized: "Not agreed: nothing is sent to the AI for this.")
    }

    private func load() async {
        if list == nil, let c = model.cache.get(Self.cacheKey, as: AIConsentList.self) { list = c.value }
        guard let api = model.api else { return }
        do { let l = try await api.aiConsents(); list = l; error = nil; model.cache.put(Self.cacheKey, l) }
        catch { if let m = shownMessage(error) { self.error = m } }
    }

    private func agree(_ c: AIConsent) async {
        guard let api = model.api, let sha = c.sha else { return }
        do { _ = try await api.aiConsentAgree(use: c.use, sha: sha); error = nil; await load() }
        catch { self.error = shownMessage(error); await load() }
    }

    private func withdraw(_ c: AIConsent) async {
        guard let api = model.api else { return }
        do { _ = try await api.aiConsentWithdraw(use: c.use); error = nil; await load() }
        catch { self.error = shownMessage(error) }
    }
}

/// The notice in full, then Agree (the sha of exactly these words goes with it).
struct AINoticeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let consent: AIConsent
    let onAgree: () async -> Void
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let w = consent.what { Text(w).font(.headline) }
                    Text(consent.notice ?? "").textSelection(.enabled).accessibilityIdentifier("aiNotice")
                }
                .padding()
            }
            .background(Theme.background)
            .navigationTitle(consent.name ?? consent.use)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(consent.inForce ? "Done" : "Cancel") { dismiss() } }
                if !consent.inForce {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Agree") { Task { await onAgree(); dismiss() } }.accessibilityIdentifier("aiAgreeConfirm")
                    }
                }
            }
        }
    }
}
