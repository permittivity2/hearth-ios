import SwiftUI
import HearthAPI
import HearthAuth
import HearthCache

/// One attached account: its suite, its session (tokens in the Keychain under its id), its API, its copy on the
/// device (the shared store seen through its id), its index, its mail as the screens show it and its outbox's state.
/// `AppModel` holds one per account; the screens see the active one through the model.
@MainActor
@Observable
final class AccountContext: Identifiable {
    let id: String
    let suite: Suite
    let sessions: SessionManager
    let api: SuiteAPI
    let cache: Cache
    /// The address the account signed in with (the record's, until the suite's own answer is known).
    var email: String?
    var index: AbilityIndex = .empty
    var account: Account?
    /// The folders, their counts and the headers on screen, with the changes in flight (`MailStore.swift`).
    var mail = MailState()
    /// A change the suite refused and the app put back, in words (shown over the mail list).
    var mailNotice: String?
    var outboxCount = 0
    var lastOutboxError: String?
    var flushing = false
    var checking = false
    /// The invite box's state (`invites`), nil where the suite has no box; when it was last asked.
    var invites: InviteStatus?
    var invitesAsked: Date?
    /// The addresses it may write from (`mail-identities`), the copy until the suite answers; when last asked.
    var identities: MailIdentities?
    var identitiesAsked: Date?

    init(record: AccountRecord, store: SessionStore, endpoints: OAuthEndpoints, cache root: Cache, urlSession: URLSession) {
        id = record.id
        email = record.email
        suite = (try? Suite.of(record.baseDomain)) ?? Suite(baseDomain: record.baseDomain,
            apiBase: URL(string: "https://api.\(record.baseDomain)/")!, loginBase: URL(string: "https://login.\(record.baseDomain)/")!,
            accountBase: URL(string: "https://account.\(record.baseDomain)/")!)
        sessions = SessionManager(store: store, accountId: record.id, endpoints: endpoints)
        api = SuiteAPI(client: HearthClient(suite: suite, tokens: sessions, session: urlSession, userAgent: "Hearth-iOS/\(AppConfig.version)"))
        cache = root.scoped(record.id)
        index = cache.get(Cache.indexKey, as: AbilityIndex.self)?.value ?? .empty
        account = cache.get(Cache.accountKey, as: Account.self)?.value
        if let f = cache.get(Cache.mailboxesKey, as: [Mailbox].self)?.value { mail.folders = f }
        invites = cache.get(Cache.invitesKey, as: InviteStatus.self)?.value
        identities = cache.get(Cache.identitiesKey, as: MailIdentities.self)?.value
        if mail.folders.isEmpty, let n = cache.get(Cache.inboxUnreadKey, as: Int64.self)?.value { mail.noteInboxUnread(n) }
    }

    var baseDomain: String { suite.baseDomain }

    /// `username@basedomain` (the header's label, the menu's rows, a notification's subtitle).
    var label: String { AccountLabel.address(email: account?.email ?? email, baseDomain: suite.baseDomain) }

    /// The realm's name as a person knows it ("MailMasker"): the suite's `realm_name`, else the base domain. The optional
    /// service is "<this name> Vault", never "Hearth Vault".
    var realmDisplayName: String {
        let n = account?.realmName?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? suite.baseDomain : n
    }

    /// The realm's numbers for the Entry Code (the fallbacks 15 and 40320 when the suite sends none).
    var entryCodeRules: EntryCodeRules { account?.app?.entryCode ?? EntryCodeRules() }

    /// The account's address as the suite has it.
    var address: String? { account?.email ?? email }

    /// The From menu's list: the suite's, else what every Hearth suite allows (its address and its own domain).
    var fromIdentities: MailIdentities? { identities ?? MailIdentities.fallback(email: address) }

    /// INBOX's unread count: the folders' when known, else the poll's.
    var unread: Int { mail.inboxUnread }

    func refreshOutboxCount() {
        let box = cache.outbox()
        outboxCount = box.count
        lastOutboxError = box.last(where: { $0.lastError != nil })?.lastError
    }
}
