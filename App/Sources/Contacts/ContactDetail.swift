import SwiftUI
import PhotosUI
import HearthAPI
import HearthCache

/// One card: the name, the company, a row of actions (call, mail, map), then every phone (a tap calls), email (a tap
/// opens a new message to it), address (a tap opens Maps), the birthday, links, labels and notes. Favorite, Edit and
/// Delete (to the trash). From the device's copy first, then the suite's answer.
struct ContactDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    let uid: String
    @Binding var editing: ContactEditTarget?
    /// The card went (deleted): leave it. nil: the navigation stack's own back.
    let gone: (() -> Void)?
    @State private var card: Contact?
    @State private var error: String?
    @State private var compose: ComposeDraft?
    @State private var confirmDelete = false
    @State private var photo: UIImage?
    @State private var photoPick: PhotosPickerItem?
    @State private var photoBusy = false
    @State private var confirmRemovePhoto = false

    private var sync: ContactsSync { ContactsSync.shared }

    var body: some View {
        let _ = sync.tick
        let shown = card.map { overlaid($0) } ?? fromList()
        ScrollView {
            VStack(spacing: 16) {
                if let error { ErrorLine(message: error).frame(maxWidth: .infinity, alignment: .leading) }
                if let c = shown {
                    header(c)
                    actions(c)
                    fields(c)
                } else if error == nil {
                    ProgressView().padding(.top, 40)
                }
            }
            .padding()
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let c = shown {
                ToolbarItem(placement: .primaryAction) {
                    Button { star(c, !c.starred) } label: { Image(systemName: c.starred ? "star.fill" : "star") }
                        .accessibilityLabel(c.starred ? "Unfavorite" : "Favorite")
                        .accessibilityIdentifier("contactStarButton")
                }
                if model.index.abilities.isEmpty || model.index.canEditContacts {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") { editing = ContactEditTarget(original: c) }.accessibilityIdentifier("editContactButton")
                    }
                    ToolbarItem(placement: .secondaryAction) {
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                            .accessibilityIdentifier("deleteContactButton")
                    }
                }
            }
        }
        .confirmationDialog("Delete this contact?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { if let c = shown { delete(c) } }
                .accessibilityIdentifier("confirmDeleteContact")
        } message: { Text("It stays in the trash for a while; Restore there brings it back.") }
        .sheet(item: $compose) { ComposeView(draft: $0) }
        .alert("Take the photo off this contact?", isPresented: $confirmRemovePhoto) {
            Button("Remove photo", role: .destructive) { Task { await removePhoto() } }.accessibilityIdentifier("confirmRemovePhoto")
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: photoPick) { _, item in
            guard let item else { return }
            Task { await setPhoto(item); photoPick = nil }
        }
        .task(id: "\(uid)-\(editing == nil)") { if editing == nil { await load() } }
        .task(id: "photo-\(uid)-\(shown?.hasPhoto == true)") { await loadPhoto(has: shown?.hasPhoto == true) }
    }

    // MARK: the photo (hearthd 0.120.0)

    private func canPhoto(_ c: Contact) -> Bool {
        !c.uid.hasPrefix("local-") && (model.index.abilities.isEmpty || model.index.hasContactPhotos)
    }

    static func photoKey(_ uid: String) -> String { "contacts:photo:\(uid)" }

    private func loadPhoto(has: Bool) async {
        if photo == nil, let d = model.cache.get(Self.photoKey(uid), as: Data.self)?.value { photo = UIImage(data: d) }
        guard has, let api = model.api, model.index.abilities.isEmpty || model.index.hasContactPhotos else { return }
        do {
            if let p = try await api.contactPhoto(uid: uid) {
                if let img = UIImage(data: p.data) { photo = img; model.cache.put(Self.photoKey(uid), p.data) }
            } else {
                photo = nil; model.cache.remove(Self.photoKey(uid))
            }
        } catch {
            // offline: the copy stays
        }
    }

    /// The picked image as a JPEG of 800 points at most on its longer side (the suite takes 2 MB at most).
    private func setPhoto(_ item: PhotosPickerItem) async {
        guard let api = model.api, let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) else { return }
        photoBusy = true; defer { photoBusy = false }
        let scale = min(1, 800 / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let small = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = small.jpegData(compressionQuality: 0.85) else { return }
        do {
            try await api.contactSetPhoto(uid: uid, data: jpeg, mimeType: "image/jpeg")
            photo = small; model.cache.put(Self.photoKey(uid), jpeg); error = nil
            await load()
        } catch { self.error = shownMessage(error) }
    }

    private func removePhoto() async {
        guard let api = model.api else { return }
        photoBusy = true; defer { photoBusy = false }
        do {
            try await api.contactRemovePhoto(uid: uid)
            photo = nil; model.cache.remove(Self.photoKey(uid)); error = nil
            await load()
        } catch { self.error = shownMessage(error) }
    }

    // MARK: parts

    private func header(_ c: Contact) -> some View {
        VStack(spacing: 8) {
            Group {
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill().frame(width: 84, height: 84).clipShape(Circle())
                        .accessibilityLabel("Photo").accessibilityIdentifier("contactPhoto")
                } else {
                    Initials(name: c.displayName, size: 84)
                }
            }
            .overlay { if photoBusy { ProgressView() } }
            if canPhoto(c) {
                HStack(spacing: 16) {
                    PhotosPicker(selection: $photoPick, matching: .images) {
                        Text(photo == nil ? "Add photo" : "Change photo").font(.footnote)
                    }
                    .accessibilityIdentifier("setPhotoButton")
                    if photo != nil {
                        Button("Remove photo", role: .destructive) { confirmRemovePhoto = true }.font(.footnote)
                            .accessibilityIdentifier("removePhotoButton")
                    }
                }
            }
            Text(c.displayName).font(.title.bold()).multilineTextAlignment(.center).accessibilityIdentifier("contactName")
            let work = [c.title, c.org].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !work.isEmpty { Text(work).foregroundStyle(Theme.secondaryText) }
            if let nick = c.nickname, !nick.isEmpty { Text("“\(nick)”").font(.subheadline).foregroundStyle(Theme.secondaryText) }
            if c.uid.hasPrefix("local-") {
                Label("Not sent to the suite yet", systemImage: "icloud.slash").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func actions(_ c: Contact) -> some View {
        HStack(spacing: 12) {
            actionButton("Call", "phone.fill", id: "contactCall", enabled: !c.allTels.isEmpty) { if let t = c.allTels.first { call(t.value) } }
            actionButton("Mail", "envelope.fill", id: "contactMail", enabled: !c.allEmails.isEmpty) { if let e = c.allEmails.first { mail(e.value) } }
            actionButton("Map", "map.fill", id: "contactMap", enabled: !(c.addresses ?? []).filter { !$0.isEmpty }.isEmpty) {
                if let a = c.addresses?.first(where: { !$0.isEmpty }) { map(a) }
            }
        }
    }

    private func actionButton(_ title: LocalizedStringKey, _ icon: String, id: String, enabled: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 4) { Image(systemName: icon).font(.title3); Text(title).font(.caption) }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func fields(_ c: Contact) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(c.allTels.enumerated()), id: \.offset) { _, t in
                fieldRow(ContactKinds.title(t.label ?? t.type), t.value, icon: "phone", id: "tel-\(t.value)") { call(t.value) }
            }
            ForEach(Array(c.allEmails.enumerated()), id: \.offset) { _, e in
                fieldRow(ContactKinds.title(e.label ?? e.type), e.value, icon: "envelope", id: "email-\(e.value)") { mail(e.value) }
            }
            ForEach(Array((c.addresses ?? []).filter { !$0.isEmpty }.enumerated()), id: \.offset) { _, a in
                fieldRow(ContactKinds.title(a.type), a.lines.joined(separator: "\n"), icon: "mappin.and.ellipse", id: "address-\(a.oneLine)") { map(a) }
            }
            if let b = c.birthdayParts {
                fieldRow(String(localized: "birthday"), Birthday.text(b), icon: "gift", id: "birthday", action: nil)
            }
            ForEach(Array((c.urls ?? []).enumerated()), id: \.offset) { _, u in
                fieldRow(ContactKinds.title(u.type), u.value, icon: "link", id: "url-\(u.value)") {
                    if let url = URL(string: u.value.contains("://") ? u.value : "https://\(u.value)") { openURL(url) }
                }
            }
            let labels = (c.labels ?? []).filter { $0 != "Starred" }
            if !labels.isEmpty {
                fieldRow(String(localized: "labels"), labels.joined(separator: ", "), icon: "tag", id: "labels", action: nil)
            }
            if let n = c.note, !n.isEmpty {
                fieldRow(String(localized: "notes"), n, icon: "note.text", id: "note", action: nil)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func fieldRow(_ kind: String, _ value: String, icon: String, id: String, action: (() -> Void)?) -> some View {
        let content = HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.tint).frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind).font(.caption).foregroundStyle(Theme.secondaryText)
                Text(value).foregroundStyle(action == nil ? Color.primary : Theme.tint).multilineTextAlignment(.leading)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .contentShape(Rectangle())
        return Group {
            if let action { Button(action: action) { content }.buttonStyle(.plain) } else { content }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    // MARK: acts

    private func call(_ number: String) {
        let digits = number.filter { $0.isNumber || $0 == "+" || $0 == "*" || $0 == "#" }
        if let u = URL(string: "tel:\(digits)") { openURL(u) }
    }

    private func mail(_ address: String) { compose = ComposeDraft(to: address) }

    private func map(_ a: ContactAddress) {
        var c = URLComponents(string: "https://maps.apple.com/")!
        c.queryItems = [URLQueryItem(name: "q", value: a.oneLine)]
        if let u = c.url { openURL(u) }
    }

    private func star(_ c: Contact, _ on: Bool) {
        guard let ctx = model.active else { return }
        Task {
            let out = await sync.submit(ContactOp(kind: on ? .star : .unstar, uid: c.uid), in: ctx)
            if let r = out.refused { error = r } else if !out.waiting { await load() }
        }
    }

    private func delete(_ c: Contact) {
        guard let ctx = model.active else { return }
        Task {
            let out = await sync.submit(ContactOp(kind: .delete, uid: c.uid), in: ctx)
            if let r = out.refused { error = r; return }
            // the list drops it at once (the overlay); the copy follows on the next answer
            if !out.waiting, let api = model.api, let fresh = try? await api.contactsAll() {
                model.cache.put(ContactsQueue.listKey, fresh)
                sync.tick += 1
            }
            if let gone { gone() } else { dismiss() }
        }
    }

    // MARK: data

    private func overlaid(_ c: Contact) -> Contact {
        let ops = ContactsQueue(cache: model.cache).ops
        return ContactsQueue.overlay(ops, on: [c]).first ?? c
    }

    /// A card not read yet: the list's row (and a new card that waits: the queue's).
    private func fromList() -> Contact? {
        let q = ContactsQueue(cache: model.cache)
        let list = model.cache.get(ContactsQueue.listKey, as: [Contact].self)?.value ?? []
        return ContactsQueue.overlay(q.ops, on: list).first { $0.uid == uid }
    }

    private func load() async {
        let key = ContactsQueue.cardKey(uid)
        if card == nil, let c = model.cache.get(key, as: Contact.self) { card = c.value }
        guard !uid.hasPrefix("local-"), let api = model.api else { return }
        do { let c = try await api.contact(uid: uid); card = c; error = nil; model.cache.put(key, c) }
        catch let e as APIError where e.isNotFound { if card == nil && fromList() == nil { error = e.message } }
        catch { if card == nil && fromList() == nil { self.error = shownMessage(error) } }
    }
}

enum Birthday {
    static func text(_ b: (year: Int?, month: Int, day: Int)) -> String {
        var comps = DateComponents()
        comps.year = b.year ?? 2000; comps.month = b.month; comps.day = b.day
        guard let d = Calendar(identifier: .gregorian).date(from: comps) else { return "" }
        if b.year == nil { return d.formatted(.dateTime.month(.wide).day()) }
        return d.formatted(.dateTime.year().month(.wide).day())
    }
}

/// A new card or an edit: the name, the company, phones, emails and addresses each with its kind, the birthday, labels,
/// notes. Save sends only what changed (with the card's etag: a change made on a phone meanwhile is refused, not
/// overwritten); offline it waits in the queue and shows at once.
struct ContactEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let original: Contact?
    let saved: (String) -> Void
    @State private var form = ContactForm()
    @State private var hasBirthday = false
    @State private var birthday = Date()
    @State private var yearKnown = true
    @State private var labelsText = ""
    @State private var error: String?
    @State private var saving = false
    @State private var started = false

    init(original: Contact?, saved: @escaping (String) -> Void) {
        self.original = original
        self.saved = saved
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("First name", text: $form.given).textContentType(.givenName).accessibilityIdentifier("givenField")
                    TextField("Last name", text: $form.family).textContentType(.familyName).accessibilityIdentifier("familyField")
                    TextField("Nickname", text: $form.nickname).accessibilityIdentifier("nicknameField")
                    TextField("Company", text: $form.org).textContentType(.organizationName).accessibilityIdentifier("orgField")
                    TextField("Job title", text: $form.title).textContentType(.jobTitle)
                    Toggle("Favorite", isOn: $form.starred).accessibilityIdentifier("favoriteToggle")
                }
                .hearthRow()
                Section("Phone") {
                    ForEach($form.tels.indices, id: \.self) { i in
                        HStack {
                            kindPicker($form.tels[i].type, ContactKinds.tel)
                            TextField("Phone", text: $form.tels[i].value).keyboardType(.phonePad).textContentType(.telephoneNumber)
                                .accessibilityIdentifier("telField-\(i)")
                        }
                    }
                    .onDelete { form.tels.remove(atOffsets: $0) }
                    Button { form.tels.append(ContactValue(value: "", type: "cell")) } label: { Label("Add phone", systemImage: "plus.circle") }
                        .accessibilityIdentifier("addPhone")
                }
                .hearthRow()
                Section("Email") {
                    ForEach($form.emails.indices, id: \.self) { i in
                        HStack {
                            kindPicker($form.emails[i].type, ContactKinds.email)
                            TextField("Email", text: $form.emails[i].value).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                                .autocorrectionDisabled().textContentType(.emailAddress).accessibilityIdentifier("emailField-\(i)")
                        }
                    }
                    .onDelete { form.emails.remove(atOffsets: $0) }
                    Button { form.emails.append(ContactValue(value: "", type: "home")) } label: { Label("Add email", systemImage: "plus.circle") }
                        .accessibilityIdentifier("addEmail")
                }
                .hearthRow()
                Section("Address") {
                    ForEach($form.addresses.indices, id: \.self) { i in
                        VStack(alignment: .leading) {
                            kindPicker($form.addresses[i].type, ContactKinds.address)
                            TextField("Street", text: optional($form.addresses[i].street), axis: .vertical).accessibilityIdentifier("streetField-\(i)")
                            HStack {
                                TextField("City", text: optional($form.addresses[i].city)).accessibilityIdentifier("cityField-\(i)")
                                TextField("Region", text: optional($form.addresses[i].region))
                            }
                            HStack {
                                TextField("Postal code", text: optional($form.addresses[i].code))
                                TextField("Country", text: optional($form.addresses[i].country))
                            }
                        }
                    }
                    .onDelete { form.addresses.remove(atOffsets: $0) }
                    Button { form.addresses.append(ContactAddress(type: "home")) } label: { Label("Add address", systemImage: "plus.circle") }
                        .accessibilityIdentifier("addAddress")
                }
                .hearthRow()
                Section("Birthday") {
                    Toggle("Birthday", isOn: $hasBirthday).accessibilityIdentifier("birthdayToggle")
                    if hasBirthday {
                        DatePicker("Date", selection: $birthday, displayedComponents: .date)
                        Toggle("Year known", isOn: $yearKnown)
                    }
                }
                .hearthRow()
                Section {
                    TextField("Labels, separated by commas", text: $labelsText).textInputAutocapitalization(.words).accessibilityIdentifier("labelsField")
                    TextField("Notes", text: $form.note, axis: .vertical).lineLimit(3...8).accessibilityIdentifier("noteField")
                } header: { Text("More") }
                .hearthRow()
                if let error { Section { ErrorLine(message: error) }.listRowBackground(Color.clear) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(original == nil ? "New contact" : "Edit contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(saving || composedForm.isBlank).accessibilityIdentifier("saveContactButton")
                }
            }
            .onAppear(perform: start)
        }
    }

    private func kindPicker(_ kind: Binding<String?>, _ kinds: [String]) -> some View {
        Menu {
            ForEach(kinds, id: \.self) { k in Button(ContactKinds.title(k)) { kind.wrappedValue = k } }
        } label: {
            Text(ContactKinds.title(kind.wrappedValue)).font(.subheadline).frame(minWidth: 56, alignment: .leading)
        }
    }

    private func optional(_ b: Binding<String?>) -> Binding<String> {
        Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = $0 })
    }

    private func start() {
        guard !started else { return }
        started = true
        if let o = original { form = ContactForm(contact: o) }
        labelsText = form.labels.filter { $0 != "Starred" }.joined(separator: ", ")
        if let b = original?.birthdayParts {
            hasBirthday = true
            yearKnown = b.year != nil
            var comps = DateComponents(); comps.year = b.year ?? 2000; comps.month = b.month; comps.day = b.day
            birthday = Calendar(identifier: .gregorian).date(from: comps) ?? Date()
        }
    }

    /// The form with the birthday and labels written as the card keeps them.
    private var composedForm: ContactForm {
        var f = form
        let kept = form.labels.filter { $0 == "Starred" }
        f.labels = kept + labelsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !hasBirthday { f.birthday = "" }
        else {
            let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: birthday)
            let written = yearKnown ? String(format: "%04d-%02d-%02d", c.year ?? 2000, c.month ?? 1, c.day ?? 1)
                                    : String(format: "--%02d-%02d", c.month ?? 1, c.day ?? 1)
            // an untouched birthday stays as the card wrote it (20010402, --0402, ...)
            if let o = original?.birthdayParts, o.month == c.month, o.day == c.day, (o.year == nil) == !yearKnown, o.year == nil || o.year == c.year {
                f.birthday = original?.birthday ?? written
            } else { f.birthday = written }
        }
        return f
    }

    private func save() async {
        guard let ctx = model.active else { return }
        saving = true
        defer { saving = false }
        let f = composedForm
        var input = ContactInput.changes(from: original, to: f)
        if original == nil, f.given.trimmingCharacters(in: .whitespaces).isEmpty, f.family.trimmingCharacters(in: .whitespaces).isEmpty {
            input.name = f.displayName
        }
        if let o = original {
            guard !input.isEmpty else { dismiss(); return }
            input.etag = o.etag
            let out = await ContactsSync.shared.submit(ContactOp(kind: .update, uid: o.uid, input: input), in: ctx)
            if let r = out.refused { error = r; return }
            saved(o.uid)
        } else {
            let out = await ContactsSync.shared.submit(ContactOp(kind: .create, uid: ContactOp.newLocalUid(), input: input), in: ctx)
            if let r = out.refused { error = r; return }
            if !out.waiting, let api = model.api, let fresh = try? await api.contactsAll() {
                model.cache.put(ContactsQueue.listKey, fresh)
                ContactsSync.shared.tick += 1
            }
            saved(out.uid)
        }
        dismiss()
    }
}
