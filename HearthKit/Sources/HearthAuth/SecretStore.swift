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

/// The session and the client id per suite, as JSON items of a `SecretStore`.
public struct SessionStore: Sendable {
    let store: SecretStore
    public init(store: SecretStore) { self.store = store }

    public func session() -> StoredSession? {
        store.read("session").flatMap { try? JSONDecoder().decode(StoredSession.self, from: $0) }
    }
    public func save(_ s: StoredSession) throws { try store.write("session", try JSONEncoder().encode(s)) }
    public func clearSession() { store.delete("session") }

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
