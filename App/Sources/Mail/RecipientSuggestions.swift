import SwiftUI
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
        }
    }
    /// What VoiceOver says of where it came from.
    var spoken: String {
        switch self {
        case .contact: return String(localized: "from your contacts")
        case .recent: return String(localized: "you wrote to them")
        }
    }
}

/// The suggestions under the field being typed in, all of them the suite's: the app's copies (the address book, Sent) at
/// once, then the suite's answer -- mail-recipients, else contacts-list's search -- merged in when it comes (only the
/// typed text is sent, 150 ms after the last key, a stale question cancelled, each answer kept for the session).
/// Offline: the copies only. Nothing comes from the phone's own contacts (import them into Hearth for that).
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
        guard cached == nil, model.online, index.hasMailRecipients || index.hasContactsList else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
            let answer = await Self.ask(api, index, q)
            if let answer, !Task.isCancelled { cache.put(id, q, answer) }
            guard !Task.isCancelled, let self, self.query == q else { return }
            self.items = suggester.suggest(q, from: locals + (answer ?? []), excluding: entered)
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

    /// The app's copies of what the suite answered, read once a compose: the address book and Sent.
    private func localCandidates(_ ctx: AccountContext) -> [RecipientCandidate] {
        if let local { return local }
        var out: [RecipientCandidate] = []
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
