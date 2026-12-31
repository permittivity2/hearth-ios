import SwiftUI
import Contacts
import HearthAPI
import HearthCache

/// The compose's fields the keyboard can be in (To, Cc and Bcc take suggestions).
enum ComposeFocus: Hashable {
    case to, cc, bcc, subject, body
    var takesSuggestions: Bool { self == .to || self == .cc || self == .bcc }
    var name: String {
        switch self {
        case .to: return String(localized: "To")
        case .cc: return String(localized: "Cc")
        case .bcc: return String(localized: "Bcc")
        case .subject: return String(localized: "Subject")
        case .body: return String(localized: "Message")
        }
    }
}

extension RecipientSource {
    var icon: String {
        switch self {
        case .contact: return "person.crop.circle"
        case .recent: return "clock.arrow.circlepath"
        case .phone, .phoneLive: return "iphone"
        }
    }
    /// What VoiceOver says of where it came from.
    var spoken: String {
        switch self {
        case .contact: return String(localized: "from your contacts")
        case .recent: return String(localized: "you wrote to them")
        case .phone: return String(localized: "imported, on this phone only")
        case .phoneLive: return String(localized: "from this phone's contacts")
        }
    }
}

/// Settings' "Suggest from my phone's contacts": the phone's own contacts (iCloud, Google, Exchange: whatever the phone
/// has), read live on this phone, kept in memory for the session and never sent anywhere, never logged. Read only
/// when the switch is on and iOS allows it; the permission is asked only by the switch.
@MainActor
final class PhoneContactsLive {
    static let key = "suggestPhoneContacts"
    static let shared = PhoneContactsLive()
    private var contacts: [LocalContact]?
    private var loading: Task<[LocalContact], Never>?

    /// `-HearthDemoPhoneContacts` (the UI tests): a made-up card, no permission asked.
    static var demo: Bool { ProcessInfo.processInfo.arguments.contains("-HearthDemoPhoneContacts") }

    static var authorized: Bool {
        if demo { return true }
        let s = CNContactStore.authorizationStatus(for: .contacts)
        if s == .authorized { return true }
        if #available(iOS 18.0, *), s == .limited { return true }
        return false
    }

    /// iOS's question, asked when the switch is turned on; true when the app may read the contacts.
    static func requestAccess() async -> Bool {
        if demo { return true }
        do { return try await CNContactStore().requestAccess(for: .contacts) } catch { return false }
    }

    func forget() { loading?.cancel(); loading = nil; contacts = nil }

    /// The phone's contacts that have an address, read once a session.
    func load() async -> [LocalContact] {
        if let contacts { return contacts }
        guard Self.authorized else { return [] }
        if Self.demo {
            let d = [LocalContact(id: "live-1", name: "Lee Livephone", emails: ["lee@live.example"])]
            contacts = d
            return d
        }
        if let loading { return await loading.value }
        let t = Task.detached(priority: .userInitiated) { () -> [LocalContact] in
            ((try? PhoneImportView.read(CNContactStore())) ?? []).filter { !$0.emails.isEmpty }
        }
        loading = t
        let list = await t.value
        if loading != nil { contacts = list }
        loading = nil
        return list
    }
}

/// The suggestions under the field being typed in: the device's sources at once, the suite's answer (only the typed
/// text is sent, 150 ms after the last key, a stale question cancelled, each answer kept for the session) merged in
/// when it comes. Offline: the device's sources only.
@MainActor
@Observable
final class RecipientLookup {
    private(set) var slot: ComposeFocus?
    private(set) var items: [RecipientSuggestion] = []
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var local: [RecipientCandidate]?

    func update(_ text: String, slot: ComposeFocus, entered: [String], model: AppModel) {
        task?.cancel()
        self.slot = slot
        let q = RecipientField.currentToken(text)
        guard let ctx = model.active, !q.trimmingCharacters(in: .whitespaces).isEmpty else { query = ""; items = []; return }
        query = q
        // an address typed out in full is not offered back to itself
        let typed = q.trimmingCharacters(in: .whitespaces)
        let entered = ReplyFrom.looksLikeAddress(typed) ? entered + [typed.lowercased()] : entered
        let suggester = RecipientSuggester(identities: ctx.fromIdentities, account: ctx.address)
        let locals = localCandidates(ctx)
        let cache = RecipientAnswerCache.shared
        let id = ctx.id, api = ctx.api, index = ctx.index
        let cached = cache.get(id, q)
        items = suggester.suggest(q, from: locals + (cached ?? []), excluding: entered)
        let wantsLive = model.suggestPhoneContacts
        let asks = cached == nil && model.online && (index.hasMailRecipients || index.hasContactsList)
        guard wantsLive || asks else { return }
        task = Task { [weak self] in
            var live: [RecipientCandidate] = []
            if wantsLive { live = RecipientSuggester.candidates(await PhoneContactsLive.shared.load(), live: true) }
            var answer = cached
            if asks {
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
                answer = await Self.ask(api, index, q)
                if let answer, !Task.isCancelled { cache.put(id, q, answer) }
            }
            guard !Task.isCancelled, let self, self.query == q else { return }
            self.items = suggester.suggest(q, from: locals + live + (answer ?? []), excluding: entered)
        }
    }

    func clear() {
        task?.cancel(); task = nil
        query = ""; items = []; slot = nil
    }

    /// mail-recipients when the suite has it, else contacts-list's search; nil when the suite did not answer.
    nonisolated static func ask(_ api: SuiteAPI, _ index: AbilityIndex, _ q: String) async -> [RecipientCandidate]? {
        do {
            if index.hasMailRecipients { return RecipientSuggester.candidates(try await api.mailRecipients(q: q, limit: 20)) }
            return RecipientSuggester.candidates(try await api.contactsList(q: q, limit: 20).items)
        } catch { return nil }
    }

    /// The device's sources, read once a compose: the contacts imported from the phone, the copy of the suite's
    /// address book, the copy of Sent.
    private func localCandidates(_ ctx: AccountContext) -> [RecipientCandidate] {
        if let local { return local }
        var out = RecipientSuggester.candidates(LocalContactsStore(account: ctx.id).load(), live: false)
        if let cards = ctx.cache.get(ContactsQueue.listKey, as: [Contact].self)?.value { out += RecipientSuggester.candidates(cards) }
        let sent = ctx.mail.folders.first { $0.role == "sent" }?.name ?? "Sent"
        if let page = ctx.cache.get(Cache.mailKey(sent), as: MailPage.self)?.value { out += RecipientSuggester.recents(fromSent: page.items) }
        local = out
        return out
    }
}

/// The rows under the field: a count (VoiceOver reads "N suggestions"), then name + address + the source's small icon.
struct RecipientSuggestionRows: View {
    let items: [RecipientSuggestion]
    let field: ComposeFocus
    let pick: (RecipientSuggestion) -> Void

    var body: some View {
        let count = items.count == 1 ? String(localized: "1 suggestion") : String(localized: "\(items.count) suggestions")
        Text(count)
            .font(.caption).foregroundStyle(Theme.secondaryText)
            .accessibilityLabel(Text(count))
            .accessibilityIdentifier("recipientSuggestions")
        ForEach(items) { s in
            Button { pick(s) } label: {
                HStack(spacing: 10) {
                    Image(systemName: s.source.icon).font(.footnote).foregroundStyle(Theme.secondaryText).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.title).foregroundStyle(.primary).lineLimit(1)
                        if s.name != nil {
                            Text(s.address).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                    if s.starred { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text([s.name, s.address, s.source.spoken].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityHint(Text("Adds to \(field.name)"))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("suggestion-\(s.id)")
        }
    }
}
