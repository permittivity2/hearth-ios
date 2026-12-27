import Foundation
import Security

/// Where the tokens live: the Keychain on a device, memory in tests.
public protocol SecretStore: Sendable {
    func read(_ key: String) -> Data?
    func write(_ key: String, _ value: Data) throws
    func delete(_ key: String)
}

/// Generic-password items of one service, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: readable by a
/// background refresh after the first unlock, never carried to another device or into a backup.
public struct KeychainStore: SecretStore {
    public let service: String
    public init(service: String) { self.service = service }

    private func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    public func read(_ key: String) -> Data? {
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    public func write(_ key: String, _ value: Data) throws {
        let q = base(key)
        let attrs: [String: Any] = [kSecValueData as String: value, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            attrs.forEach { add[$0.key] = $0.value }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AuthError(String(localized: "the Keychain refused to keep the sign-in (\(status))")) }
    }

    public func delete(_ key: String) { SecItemDelete(base(key) as CFDictionary) }
}

/// For tests and previews.
public final class MemoryStore: SecretStore, @unchecked Sendable {
    private var items: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func read(_ key: String) -> Data? { lock.withLock { items[key] } }
    public func write(_ key: String, _ value: Data) throws { lock.withLock { items[key] = value } }
    public func delete(_ key: String) { _ = lock.withLock { items.removeValue(forKey: key) } }
    public var keys: [String] { lock.withLock { Array(items.keys) } }
}

/// The access/refresh pair with its expiry.
public struct TokenSet: Codable, Sendable, Hashable {
    public var accessToken: String
    public var refreshToken: String?
    /// Seconds since 1970.
    public var expiresAt: Double
    public var scope: String?
    public init(accessToken: String, refreshToken: String?, expiresAt: Double, scope: String?) {
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.expiresAt = expiresAt; self.scope = scope
    }
    /// Expired, or within a minute of it.
    public func isExpired(now: Double) -> Bool { now >= expiresAt - 60 }

    public static func from(_ answer: TokenResponse, now: Double, keeping oldRefresh: String? = nil, oldScope: String? = nil) -> TokenSet {
        TokenSet(accessToken: answer.accessToken, refreshToken: answer.refreshToken ?? oldRefresh,
                 expiresAt: now + Double(answer.expiresIn ?? 3600), scope: answer.scope ?? oldScope)
    }
}

/// One signed-in session of one suite.
public struct StoredSession: Codable, Sendable, Hashable {
    public var baseDomain: String
    public var email: String?
    public var clientId: String
    public var oauth: OAuthMetadata
    public var tokens: TokenSet
    public init(baseDomain: String, email: String?, clientId: String, oauth: OAuthMetadata, tokens: TokenSet) {
        self.baseDomain = baseDomain; self.email = email; self.clientId = clientId; self.oauth = oauth; self.tokens = tokens
    }
}

/// One attached account: a suite (its base domain) and the address signed in there. `id` is the app's own name for
/// it (a UUID), the key of its session, its copy on the device and its outbox.
public struct AccountRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var baseDomain: String
    public var email: String?
    public init(id: String, baseDomain: String, email: String?) { self.id = id; self.baseDomain = baseDomain; self.email = email }

    /// The same account: the same suite and the same address (an unknown address matches nothing).
    public func isSame(baseDomain bd: String, email e: String?) -> Bool {
        guard let email, let e else { return false }
        return baseDomain == bd && email.lowercased() == e.lowercased()
    }
}

/// The attached accounts, the session of each and the client id per suite, as JSON items of a `SecretStore`:
/// `accounts` (the list, in the order attached), `session:<id>` per account, `client:<bd>:<redirect>` per suite
/// (one registration per suite, shared by the accounts of that suite). 0.2.0 kept one item `session`;
/// `migrateLegacySession` moves it into the list once.
public struct SessionStore: Sendable {
    let store: SecretStore
    public init(store: SecretStore) { self.store = store }

    static let accountsKey = "accounts"
    static let legacySessionKey = "session"
    static func sessionKey(_ id: String) -> String { "session:\(id)" }

    // MARK: the accounts

    public func accounts() -> [AccountRecord] {
        store.read(Self.accountsKey).flatMap { try? JSONDecoder().decode([AccountRecord].self, from: $0) } ?? []
    }

    public func saveAccounts(_ list: [AccountRecord]) throws {
        try store.write(Self.accountsKey, try JSONEncoder().encode(list))
    }

    /// Adds the account, or replaces the record with the same id.
    public func upsert(_ record: AccountRecord) throws {
        var list = accounts()
        if let i = list.firstIndex(where: { $0.id == record.id }) { list[i] = record } else { list.append(record) }
        try saveAccounts(list)
    }

    /// The account's session and record gone; the suite's client id too when no other account of that suite is left.
    public func removeAccount(_ id: String, redirect: String) {
        var list = accounts()
        let gone = list.first { $0.id == id }
        list.removeAll { $0.id == id }
        try? saveAccounts(list)
        clearSession(id)
        if let gone, !list.contains(where: { $0.baseDomain == gone.baseDomain }) {
            forgetClientId(for: gone.baseDomain, redirect: redirect)
        }
    }

    /// Everything of every account (the UI tests' fresh start); client ids stay (they are the suite's, not a person's).
    public func removeAllAccounts() {
        for a in accounts() { clearSession(a.id) }
        store.delete(Self.accountsKey)
        store.delete(Self.legacySessionKey)
    }

    /// 0.2.0's one session becomes the first account (no new sign-in); the id it got, or nil when there was nothing
    /// to move. Run before the accounts are read; a second run finds nothing.
    @discardableResult
    public func migrateLegacySession(newId: () -> String = { UUID().uuidString }) -> String? {
        guard let data = store.read(Self.legacySessionKey),
              let s = try? JSONDecoder().decode(StoredSession.self, from: data) else { return nil }
        if let same = accounts().first(where: { $0.isSame(baseDomain: s.baseDomain, email: s.email) }) {
            store.delete(Self.legacySessionKey)
            return same.id
        }
        let id = newId()
        do {
            try store.write(Self.sessionKey(id), data)
            try upsert(AccountRecord(id: id, baseDomain: s.baseDomain, email: s.email))
        } catch {
            return nil   // the Keychain refused: keep the old item, try again next start
        }
        store.delete(Self.legacySessionKey)
        return id
    }

    // MARK: sessions

    public func session(_ id: String) -> StoredSession? {
        store.read(Self.sessionKey(id)).flatMap { try? JSONDecoder().decode(StoredSession.self, from: $0) }
    }
    public func save(_ s: StoredSession, for id: String) throws { try store.write(Self.sessionKey(id), try JSONEncoder().encode(s)) }
    public func clearSession(_ id: String) { store.delete(Self.sessionKey(id)) }

    // MARK: the client per suite

    public func clientId(for baseDomain: String, redirect: String) -> String? {
        store.read("client:\(baseDomain):\(redirect)").flatMap { String(data: $0, encoding: .utf8) }
    }
    public func saveClientId(_ id: String, for baseDomain: String, redirect: String) {
        try? store.write("client:\(baseDomain):\(redirect)", Data(id.utf8))
    }
    /// The next sign-in registers the app again: the suite may have removed the client (the login then answers
    /// "Unknown OAuth client." in the sheet, which the app cannot read).
    public func forgetClientId(for baseDomain: String, redirect: String) {
        store.delete("client:\(baseDomain):\(redirect)")
    }
}
