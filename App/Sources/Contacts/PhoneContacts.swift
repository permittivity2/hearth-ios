import SwiftUI
import Contacts
import HearthAPI
import HearthCache

/// The words the import screen shows (and the tests check), as Gardner set them.
enum PhoneContactsWords {
    static let promise = String(localized: "Contacts imported here stay on this phone only. They are never sent to the server. Syncing contacts to the server will need an encrypted account.")
    static let marker = String(localized: "On this phone only")
}

/// "Import from this phone": the phone's own address book read (the permission is asked only when the button is
/// pressed) into a store of this device alone (`LocalContactsStore`), shown in the list marked "On this phone only",
/// never sent anywhere.
struct PhoneImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onChange: () -> Void
    @State private var count = 0
    @State private var working = false
    @State private var result: String?
    @State private var error: String?
    @State private var confirmRemove = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label { Text(PhoneContactsWords.promise).accessibilityIdentifier("phoneImportPromise") } icon: { Image(systemName: "iphone") }
                }
                .hearthRow()
                Section {
                    Button { Task { await importNow() } } label: {
                        HStack { Text("Import from this phone"); if working { Spacer(); ProgressView() } }
                    }
                    .disabled(working)
                    .accessibilityIdentifier("phoneImportButton")
                    if let result { Text(result).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("phoneImportResult") }
                    if let error { ErrorLine(message: error) }
                } footer: {
                    Text("iOS asks first whether the app may read this phone's contacts. Importing again updates the ones imported before.")
                }
                .hearthRow()
                if count > 0 {
                    Section {
                        Button("Remove the \(count) imported contacts from this phone", role: .destructive) { confirmRemove = true }
                            .accessibilityIdentifier("phoneImportRemove")
                    } footer: { Text("Only the app's copy goes; the phone's own contacts stay as they are.") }
                    .hearthRow()
                }
            }
            .hearthList()
            .navigationTitle("Import from this phone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Remove the imported contacts from the app?", isPresented: $confirmRemove) {
                Button("Remove", role: .destructive) { store.removeAll(); count = 0; result = nil; onChange() }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear { count = store.load().count }
        }
    }

    private var store: LocalContactsStore { LocalContactsStore(account: model.active?.id ?? "-") }

    private func importNow() async {
        working = true; defer { working = false }
        error = nil
        // `-HearthDemoPhoneContacts` (the UI tests): two made-up cards, no permission asked
        if ProcessInfo.processInfo.arguments.contains("-HearthDemoPhoneContacts") {
            let list = (try? store.merge([LocalContact(id: "demo-p1", name: "Pat Phoneonly", emails: ["pat@phone.example"], phones: ["+1 555 0199"]),
                                          LocalContact(id: "demo-p2", name: "Quinn Device", org: "Here Inc")])) ?? []
            count = list.count; result = String(localized: "2 contacts imported. They stay on this phone only."); onChange()
            return
        }
        let cn = CNContactStore()
        do {
            let ok = try await cn.requestAccess(for: .contacts)
            guard ok else { error = String(localized: "The app may not read this phone's contacts (Settings › Privacy › Contacts)."); return }
            let imported = try await Task.detached(priority: .userInitiated) { try Self.read(cn) }.value
            let list = try store.merge(imported)
            count = list.count
            result = imported.count == 1 ? String(localized: "1 contact imported. It stays on this phone only.")
                : String(localized: "\(imported.count) contacts imported. They stay on this phone only.")
            onChange()
        } catch { self.error = error.localizedDescription }
    }

    nonisolated static func read(_ cn: CNContactStore) throws -> [LocalContact] {
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactEmailAddressesKey,
                    CNContactPhoneNumbersKey, CNContactIdentifierKey] as [CNKeyDescriptor]
        var out: [LocalContact] = []
        try cn.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            let name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            out.append(LocalContact(id: c.identifier, name: name, org: c.organizationName.isEmpty ? nil : c.organizationName,
                                    emails: c.emailAddresses.map { $0.value as String }, phones: c.phoneNumbers.map { $0.value.stringValue }))
        }
        return out
    }
}

/// A contact imported from this phone: read only, marked as kept on this device alone.
struct LocalContactDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let id: String
    @State private var compose: ComposeDraft?

    var body: some View {
        let c = LocalContactsStore(account: model.active?.id ?? "-").load().first { $0.id == id }
        ScrollView {
            VStack(spacing: 14) {
                if let c {
                    Initials(name: c.displayName, size: 84)
                    Text(c.displayName).font(.title.bold()).accessibilityIdentifier("contactName")
                    if let o = c.org, !o.isEmpty { Text(o).foregroundStyle(Theme.secondaryText) }
                    Label(PhoneContactsWords.marker, systemImage: "iphone").font(.footnote).foregroundStyle(Theme.secondaryText)
                        .accessibilityIdentifier("phoneOnlyMarker")
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(c.phones, id: \.self) { p in
                            row("phone", p) { if let u = URL(string: "tel:\(p.filter { $0.isNumber || $0 == "+" })") { openURL(u) } }
                        }
                        ForEach(c.emails, id: \.self) { e in row("envelope", e) { compose = ComposeDraft(to: e) } }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Text(PhoneContactsWords.promise).font(.footnote).foregroundStyle(Theme.secondaryText)
                } else {
                    EmptyState(systemImage: "iphone", text: "Not on this phone any more")
                }
            }
            .padding()
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $compose) { ComposeView(draft: $0) }
    }

    private func row(_ icon: String, _ value: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.tint).frame(width: 22)
                Text(value).foregroundStyle(Theme.tint)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .buttonStyle(.plain)
    }
}
