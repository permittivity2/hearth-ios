import SwiftUI
import UIKit
import Contacts
import HearthAPI
import HearthCache

/// The words the import shows (and the tests check), as Gardner set them.
enum PhoneContactsWords {
    static let promise = String(localized: "These contacts will be stored on your Hearth server in your address book.")
    static let action = String(localized: "Import my phone's contacts into Hearth")
}

/// One account of the phone's address book (iCloud, Google, Exchange, the phone itself) and its cards.
struct PhoneContainer: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var cards: [PhoneCard]
}

/// Reads the phone's address book (CNContactStore; iOS has already merged iCloud, Google and Exchange into it), one
/// container at a time. `-HearthDemoPhoneContacts` (the UI tests): two made-up containers, no permission asked.
enum PhoneBook {
    static var demo: Bool { ProcessInfo.processInfo.arguments.contains("-HearthDemoPhoneContacts") }

    static func demoContainers() -> [PhoneContainer] {
        func c(_ id: String, _ g: String, _ f: String, _ e: String?, _ box: String) -> PhoneCard {
            var k = PhoneCard(id: id, given: g, family: f, emails: e.map { [ContactValue(value: $0, type: "home")] } ?? [], container: box)
            if id == "demo-p1" { k.tels = [ContactValue(value: "+1 555 0199", type: "cell")] }
            return k
        }
        return [PhoneContainer(id: "icloud", name: "iCloud", cards: [c("demo-p3", "Lee", "Livephone", "lee@live.example", "iCloud"),
                                                                    c("demo-p1", "Pat", "Phoneonly", "pat@phone.example", "iCloud")]),
                PhoneContainer(id: "google", name: "Google", cards: [c("demo-p4", "Gil", "Google", "gil@google.example", "Google")])]
    }

    /// iOS's question, asked when the person starts the import (and only then); true when the app may read.
    static func requestAccess() async -> Bool {
        if demo { return true }
        do { return try await CNContactStore().requestAccess(for: .contacts) } catch { return false }
    }

    nonisolated static func containers() throws -> [PhoneContainer] {
        let store = CNContactStore()
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey, CNContactNamePrefixKey, CNContactNameSuffixKey,
                    CNContactNicknameKey, CNContactOrganizationNameKey, CNContactJobTitleKey, CNContactEmailAddressesKey,
                    CNContactPhoneNumbersKey, CNContactUrlAddressesKey, CNContactPostalAddressesKey, CNContactBirthdayKey,
                    CNContactIdentifierKey, CNContactThumbnailImageDataKey] as [CNKeyDescriptor]
        var out: [PhoneContainer] = []
        var seen = Set<String>()
        for box in try store.containers(matching: nil) {
            let name = containerName(box)
            let pred = CNContact.predicateForContactsInContainer(withIdentifier: box.identifier)
            let list = try store.unifiedContacts(matching: pred, keysToFetch: keys).compactMap { c -> PhoneCard? in
                guard seen.insert(c.identifier).inserted else { return nil }
                return card(c, container: name)
            }
            out.append(PhoneContainer(id: box.identifier, name: name, cards: list.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }))
        }
        return out
    }

    nonisolated static func containerName(_ box: CNContainer) -> String {
        if !box.name.isEmpty { return box.name }
        switch box.type {
        case .local: return String(localized: "On my iPhone")
        case .exchange: return "Exchange"
        case .cardDAV: return String(localized: "Account")
        default: return String(localized: "Contacts")
        }
    }

    nonisolated static func label(_ l: String?) -> String? {
        switch l {
        case CNLabelHome: return "home"
        case CNLabelWork: return "work"
        case CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone: return "cell"
        case CNLabelPhoneNumberMain: return "main"
        case CNLabelPhoneNumberHomeFax, CNLabelPhoneNumberWorkFax: return "fax"
        case CNLabelPhoneNumberPager: return "pager"
        case nil: return nil
        default: return "other"
        }
    }

    nonisolated static func card(_ c: CNContact, container: String) -> PhoneCard {
        var k = PhoneCard(id: c.identifier, given: c.givenName, family: c.familyName, org: c.organizationName,
                          emails: c.emailAddresses.map { ContactValue(value: $0.value as String, type: label($0.label)) },
                          tels: c.phoneNumbers.map { ContactValue(value: $0.value.stringValue, type: label($0.label)) }, container: container)
        k.middle = c.middleName; k.prefix = c.namePrefix; k.suffix = c.nameSuffix; k.nickname = c.nickname; k.title = c.jobTitle
        k.urls = c.urlAddresses.map { ContactValue(value: $0.value as String) }
        k.addresses = c.postalAddresses.map { a in
            let p = a.value, t = label(a.label)
            return ContactAddress(type: t == "work" || t == "home" ? t : "other", street: p.street, city: p.city,
                                  region: p.state, code: p.postalCode, country: p.country)
        }
        if let b = c.birthday, let m = b.month, let d = b.day {
            k.birthday = b.year.map { String(format: "%04d-%02d-%02d", $0, m, d) } ?? String(format: "--%02d-%02d", m, d)
        }
        k.photo = c.thumbnailImageData
        return k
    }
}

/// "Import my phone's contacts into Hearth": the permission asked at the start, the accounts to read chosen, a preview
/// with every card ticked (searchable, untick what should stay out), and only the Upload button sends anything -- to
/// the Hearth address book, in batches, stoppable; importing again updates what changed (`PhoneImport`).
/// `preset`: cards to offer straight away (the retired "On this phone only" list), then `uploaded` once they went.
struct PhoneImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var preset: [PhoneCard]? = nil
    let onChange: () -> Void
    var uploaded: () -> Void = {}

    enum Step { case intro, accounts, preview, sending, done }
    @State private var step: Step = .intro
    @State private var containers: [PhoneContainer] = []
    @State private var chosenBoxes: Set<String> = []
    @State private var photos = false
    @State private var picked: Set<String> = []
    @State private var query = ""
    @State private var progress = PhoneImport.Progress()
    @State private var error: String?
    @State private var working = false
    @State private var job: Task<Void, Never>?

    private var ledger: ImportLedger { ImportLedger(account: model.active?.id ?? "-") }
    private var cards: [PhoneCard] {
        if let preset { return preset.filter(\.isUsable) }
        return containers.filter { chosenBoxes.contains($0.id) }.flatMap(\.cards).filter(\.isUsable)
    }
    private var chosen: [PhoneCard] { cards.filter { picked.contains($0.id) } }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .intro: intro
                case .accounts: accounts
                case .preview: preview
                case .sending, .done: sending
                }
            }
            .hearthList()
            .navigationTitle("Import into Hearth")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if step != .sending && step != .done { Button("Cancel") { dismiss() }.accessibilityIdentifier("phoneImportClose") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if step == .done { Button("Done") { dismiss() }.accessibilityIdentifier("phoneImportDone") }
                }
            }
            .interactiveDismissDisabled(step == .sending)
        }
        .onAppear {
            if let preset, step == .intro { picked = Set(preset.map(\.id)); step = .preview }
        }
    }

    private var intro: some View {
        List {
            Section {
                Label { Text(PhoneContactsWords.promise).accessibilityIdentifier("phoneImportPromise") } icon: { Image(systemName: "server.rack") }
                Text("iOS asks first whether the app may read this phone's contacts (those of iCloud, Google, Exchange and the phone itself). You choose the accounts, then see every contact before anything is sent. Importing again later updates the ones sent before.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            .hearthRow()
            Section {
                Button { Task { await start() } } label: {
                    HStack { Text("Choose contacts"); if working { Spacer(); ProgressView() } }
                }
                .disabled(working)
                .accessibilityIdentifier("phoneImportStart")
                if let error { ErrorLine(message: error) }
            }
            .hearthRow()
        }
    }

    private var accounts: some View {
        List {
            Section {
                ForEach(containers) { box in
                    Toggle(isOn: Binding(get: { chosenBoxes.contains(box.id) }, set: { on in if on { chosenBoxes.insert(box.id) } else { chosenBoxes.remove(box.id) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(box.name)
                            Text(box.cards.count == 1 ? String(localized: "1 contact") : String(localized: "\(box.cards.count) contacts"))
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .accessibilityIdentifier("container-\(box.name)")
                }
            } header: { Text("Accounts on this phone") }
            .hearthRow()
            Section {
                Toggle("Include photos", isOn: $photos).accessibilityIdentifier("phoneImportPhotos")
            } footer: { Text("Off: the names, addresses and numbers only.") }
            .hearthRow()
            Section {
                Button("Next") { picked = Set(cards.map(\.id)); step = .preview }
                    .disabled(cards.isEmpty)
                    .accessibilityIdentifier("phoneImportNext")
            }
            .hearthRow()
        }
    }

    private var preview: some View {
        let plan = PhoneImport.plan(chosen, ledger: ledger.load(), photos: photos)
        let shown = cards.filter { $0.matches(query) }
        return List {
            Section {
                Text(String(localized: "\(chosen.count) of \(cards.count) contacts selected"))
                    .font(.headline)
                    .accessibilityIdentifier("phoneImportCount")
                Text(String(localized: "\(plan.new.count) new, \(plan.changed.count) changed since the last import, \(plan.unchanged) already in Hearth as they are."))
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("phoneImportPlan")
                Text(PhoneContactsWords.promise).font(.footnote).foregroundStyle(Theme.secondaryText)
                HStack {
                    Button("Select all") { picked = Set(cards.map(\.id)) }.buttonStyle(.borderless).accessibilityIdentifier("phoneImportAll")
                    Spacer()
                    Button("Select none") { picked = [] }.buttonStyle(.borderless).accessibilityIdentifier("phoneImportNone")
                }
            }
            .hearthRow()
            Section {
                ForEach(shown) { c in
                    Button { if picked.contains(c.id) { picked.remove(c.id) } else { picked.insert(c.id) } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: picked.contains(c.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(picked.contains(c.id) ? Theme.tint : Theme.secondaryText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.displayName).foregroundStyle(.primary).lineLimit(1)
                                if let e = c.emails.first?.value ?? c.tels.first?.value {
                                    Text(e).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(c.displayName))
                    .accessibilityValue(Text(picked.contains(c.id) ? "selected" : "not selected"))
                    .accessibilityAddTraits(picked.contains(c.id) ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("pick-\(c.displayName)")
                }
            }
            .hearthRow()
            Section {
                Button { begin(plan) } label: {
                    Text(chosen.count == 1 ? String(localized: "Upload 1 contact to Hearth") : String(localized: "Upload \(chosen.count) contacts to Hearth"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty || !model.online)
                .accessibilityIdentifier("phoneImportUpload")
                if !model.online { Text("Offline: the upload waits for the network.").font(.footnote).foregroundStyle(Theme.secondaryText) }
            }
            .listRowBackground(Color.clear)
        }
        .searchable(text: $query, prompt: "Search the phone's contacts")
    }

    private var sending: some View {
        List {
            Section {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .accessibilityIdentifier("phoneImportProgress")
                Text(String(localized: "\(progress.done) of \(progress.total) sent")).font(.footnote).foregroundStyle(Theme.secondaryText)
                if step == .done {
                    Text(summary).accessibilityIdentifier("phoneImportResult")
                    if let error { ErrorLine(message: error) }
                } else {
                    Button("Stop", role: .destructive) { job?.cancel() }.accessibilityIdentifier("phoneImportStop")
                }
            } footer: {
                Text("Stopped or interrupted, the next import goes on where this one stopped.")
            }
            .hearthRow()
        }
    }

    private var summary: String {
        var s = String(localized: "\(progress.added) added, \(progress.updated) updated, \(progress.existed + progress.unchanged) already in Hearth.")
        if progress.failed > 0 { s += " " + String(localized: "\(progress.failed) refused by the server.") }
        if progress.cancelled { s += " " + String(localized: "Stopped: import again to send the rest.") }
        return s
    }

    private func start() async {
        error = nil
        working = true; defer { working = false }
        guard await PhoneBook.requestAccess() else {
            error = String(localized: "The app may not read this phone's contacts (Settings › Privacy › Contacts).")
            return
        }
        do {
            containers = PhoneBook.demo ? PhoneBook.demoContainers() : try await Task.detached(priority: .userInitiated) { try PhoneBook.containers() }.value
            chosenBoxes = Set(containers.map(\.id))
            step = .accounts
        } catch { self.error = error.localizedDescription }
    }

    /// Only here does anything leave the phone: the preview's Upload. iOS is asked for time to finish if the app goes to
    /// the background meanwhile; what was sent is in the ledger either way.
    private func begin(_ plan: PhoneImport.Plan) {
        guard let api = model.api else { return }
        step = .sending
        error = nil
        let ledger = self.ledger, photos = self.photos
        let bg = UIApplication.shared.beginBackgroundTask(withName: "hearth.contacts.import") { }
        job = Task {
            do {
                let r = try await PhoneImport.run(plan, api: api, ledger: ledger, photos: photos) { p in
                    Task { @MainActor in progress = p }
                }
                progress = r
                if !r.cancelled && r.failed == 0 { uploaded() }
            } catch {
                progress.cancelled = Task.isCancelled
                self.error = shownMessage(error)
            }
            step = .done
            // the address book changed: the suggestions ask the suite afresh
            RecipientAnswerCache.shared.clear()
            onChange()
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) }
        }
    }
}
