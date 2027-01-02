import Foundation
import Security
import CryptoKit
import HearthChat
import HearthChatKit

/// The phone's own key for the chat store (hearth-chat-core 0.3.0, `docs/mobile-bindings.md` in the core): 32 random bytes
/// from the core's `generateDeviceKey()`, made ONCE per account on this phone at the first use of chat, and kept in a
/// Keychain item that never leaves it (`WhenUnlockedThisDeviceOnly`, never synchronised to iCloud, never in a backup)
/// -- **encrypted to a Secure Enclave P-256 key** (ECIES, `SecKeyCreateEncryptedData`) wherever the phone has one, so a
/// copy of the Keychain alone cannot answer. Nobody types anything to get it: the store opens by itself when the app is
/// let in (the Entry Code, if the person has one, is the app's own gate and never touches this).
///
/// Where there is no Secure Enclave (the Simulator) the item holds the 32 bytes unsealed, still `WhenUnlockedThisDeviceOnly`;
/// `enclave` says which. Losing the item (the app deleted and put back, the Keychain reset, a backup restored onto another
/// phone) makes the store unreadable: that is the point, and chat is then reset (it says so, one button).
enum ChatDeviceKey {
    /// What `load` says when the store is there but its key is not.
    struct Gone: Error, LocalizedError { var errorDescription: String? { "this phone\u{2019}s key for chat is gone" } }

    static var service: String { AppConfig.bundleId + ".chat-devicekey" }
    static func keyTag(_ account: String) -> Data { Data((AppConfig.bundleId + ".chat-enclave." + account).utf8) }

    /// Whether this phone seals the key with its Secure Enclave.
    static var enclave: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return SecureEnclave.isAvailable
        #endif
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    static func exists(account: String) -> Bool {
        var q = query(account)
        q[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    /// The 32 bytes (the caller zeroes them after the call). `Gone` when there is no item.
    static func load(account: String) throws -> Data {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecItemNotFound { throw Gone() }
        guard st == errSecSuccess, let stored = out as? Data, let first = stored.first else { throw ChatProblem("The Keychain answered \(st).") }
        let body = Data(stored.dropFirst())
        if first == 1 { return try unseal(body, account: account) }
        return body
    }

    /// First use: a NEW key from the core, kept (any item an earlier install left is replaced). Returns the bytes.
    static func make(account: String) throws -> Data {
        erase(account: account)
        let fresh = try generateDeviceKey()
        let stored: Data = enclave ? Data([1]) + (try seal(fresh, account: account)) : Data([0]) + fresh
        var add = query(account)
        add[kSecValueData as String] = stored
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let st = SecItemAdd(add as CFDictionary, nil)
        guard st == errSecSuccess else { throw ChatProblem("The Keychain refused this phone\u{2019}s key for chat (\(st)).") }
        return fresh
    }

    private static func enclaveKey(_ account: String, create: Bool) throws -> SecKey {
        let tag = keyTag(account)
        let find: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag,
                                   kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecReturnRef as String: true]
        var ref: CFTypeRef?
        if SecItemCopyMatching(find as CFDictionary, &ref) == errSecSuccess, let k = ref { return k as! SecKey }
        guard create else { throw Gone() }
        var e: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &e) else {
            throw ChatProblem("No access control for the enclave key.")
        }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true, kSecAttrApplicationTag as String: tag, kSecAttrAccessControl as String: ac],
        ]
        guard let k = SecKeyCreateRandomKey(attrs as CFDictionary, &e) else { throw ChatProblem("The Secure Enclave made no key.") }
        return k
    }

    private static func seal(_ plain: Data, account: String) throws -> Data {
        let key = try enclaveKey(account, create: true)
        guard let pub = SecKeyCopyPublicKey(key) else { throw ChatProblem("No public half of the enclave key.") }
        var e: Unmanaged<CFError>?
        guard let c = SecKeyCreateEncryptedData(pub, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM, plain as CFData, &e) else {
            throw ChatProblem("The enclave key did not encrypt.")
        }
        return c as Data
    }

    private static func unseal(_ sealed: Data, account: String) throws -> Data {
        let key = try enclaveKey(account, create: false)
        var e: Unmanaged<CFError>?
        guard let p = SecKeyCreateDecryptedData(key, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM, sealed as CFData, &e) else {
            throw Gone()
        }
        return p as Data
    }

    /// Chat forgotten or reset on this phone: the key and the enclave key go too.
    static func erase(account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: keyTag(account)] as CFDictionary)
    }

    /// Bytes overwritten after use.
    static func zero(_ d: inout Data) { d.withUnsafeMutableBytes { p in if let b = p.baseAddress { _ = memset_s(b, p.count, 0, p.count) } } }
}

/// The items of chat release 1 (0.14.0: the words-locked store) that no longer exist: a reset or a forget removes them
/// too, so nothing of the alpha stays in the Keychain. Their names are kept here only to delete them.
enum LegacyChatItems {
    static func erase(account: String) {
        let base = AppConfig.bundleId
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: base + ".chat-secret", kSecAttrAccount as String: account] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: base + ".chat-floor", kSecAttrAccount as String: account] as CFDictionary)
        // the cached unlock's items: one per name, the account attribute "<account>|<name>"
        let all: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: base + ".chat-session",
                                  kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var out: CFTypeRef?
        if SecItemCopyMatching(all as CFDictionary, &out) == errSecSuccess, let rows = out as? [[String: Any]] {
            for r in rows {
                guard let a = r[kSecAttrAccount as String] as? String, a.hasPrefix(account + "|") else { continue }
                SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: base + ".chat-session", kSecAttrAccount as String: a] as CFDictionary)
            }
        }
    }
    static var services: [String] { [".chat-secret", ".chat-floor", ".chat-session"].map { AppConfig.bundleId + $0 } }
}

/// Where the store lives: Application Support/chat/, never in a backup (`isExcludedFromBackup` on the folder), files
/// made in it protected `complete` (unreadable while the phone is locked: nothing of chat runs then -- the background
/// check reads only `ChatHintStore`). One file per attached account.
enum ChatFiles {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("chat", isDirectory: true)
    }

    static func storePath(account: String) throws -> String {
        var dir = folder
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        }
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dir.path)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        return dir.appendingPathComponent("\(account).store").path
    }

    /// After a write: the store file itself protected `complete` too (the core writes a new file and renames it).
    static func protect(account: String) {
        let p = folder.appendingPathComponent("\(account).store").path
        if FileManager.default.fileExists(atPath: p) { try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: p) }
    }
}

/// What the background check may know while the store is locked: this phone's device id and the cursor it processed
/// (no text, no name, no key -- metadata the relay itself holds), in a Keychain item readable after the first unlock
/// since the phone started (`AfterFirstUnlockThisDeviceOnly`), so a background refresh can count what waits.
enum ChatHintStore {
    static var service: String { AppConfig.bundleId + ".chat-hint" }
    static func load(account: String) -> LockedCheck.Hint? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(LockedCheck.Hint.self, from: d)
    }
    static func save(_ h: LockedCheck.Hint, account: String) {
        guard let d = try? JSONEncoder().encode(h) else { return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        let upd: [String: Any] = [kSecValueData as String: d]
        if SecItemUpdate(q as CFDictionary, upd as CFDictionary) == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = d
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
    static func remove(account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

/// The relay's reset epoch this phone recorded when chat was set up here (`reset_epoch` of hearthd 0.147.0's chat
/// reset; 0 = a realm that has none), per account, in a Keychain item (this device only, after the first unlock). A
/// chat store with no record is from before the strict setup (the alpha): it is erased, never opened. The record goes
/// with the store (forget, reset) -- the device secret's twin in what a reset must delete.
enum ChatEpochStore {
    static var service: String { AppConfig.bundleId + ".chat-epoch" }
    private static func q(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    static func load(account: String) -> Int? {
        var r = q(account)
        r[kSecReturnData as String] = true
        r[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(r as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let s = String(data: d, encoding: .utf8) else { return nil }
        return Int(s)
    }
    static func save(_ epoch: Int, account: String) {
        let d = Data(String(epoch).utf8)
        if SecItemUpdate(q(account) as CFDictionary, [kSecValueData as String: d] as CFDictionary) == errSecItemNotFound {
            var add = q(account)
            add[kSecValueData as String] = d
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
    static func remove(account: String) { SecItemDelete(q(account) as CFDictionary) }
}

/// Chat devices still to be removed from the realm (`PendingRemoval`), in a Keychain item of their own (this device
/// only, after the first unlock), so they outlive the chat store they came from and are tried again at each start, on
/// the way back to the foreground, when the network comes back and in the background check.
enum PendingRemovalStore {
    static var service: String { AppConfig.bundleId + ".chat-pending" }
    private static let lock = NSLock()
    private static let key = "pending"
    static func load() -> [PendingRemoval] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return [] }
        return (try? JSONDecoder().decode([PendingRemoval].self, from: d)) ?? []
    }
    static func save(_ list: [PendingRemoval]) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        if list.isEmpty { SecItemDelete(q as CFDictionary); return }
        guard let d = try? JSONEncoder().encode(list) else { return }
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: d] as CFDictionary) == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = d
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
    static func add(_ p: PendingRemoval) {
        lock.lock(); defer { lock.unlock() }
        var l = load()
        if !l.contains(p) { l.append(p); save(l) }
    }
    static func replace(_ f: ([PendingRemoval]) -> [PendingRemoval]) {
        lock.lock(); defer { lock.unlock() }
        save(f(load()))
    }
}

#if DEBUG
/// `-HearthDemoChatProbe` (the UI tests): which of the phone's own chat items exist, as one line -- the reset screen
/// shows it so a test can see that the store file AND the Keychain items the core cannot reach (the device key, the
/// hint, the recorded epoch) are gone.
enum ChatLocalProbe {
    static func summary(account: String) -> String {
        func has(_ service: String, _ acct: String? = nil, prefix: Bool = false) -> Bool {
            var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
            if let acct, !prefix { q[kSecAttrAccount as String] = acct }
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let rows = out as? [[String: Any]] else { return false }
            guard let acct, prefix else { return !rows.isEmpty }
            return rows.contains { ($0[kSecAttrAccount as String] as? String)?.hasPrefix(acct) == true }
        }
        let store = FileManager.default.fileExists(atPath: ChatFiles.folder.appendingPathComponent("\(account).store").path)
        let parts: [(String, Bool)] = [
            ("store", store), ("key", has(ChatDeviceKey.service, account)), ("hint", has(ChatHintStore.service, account)),
            ("epoch", has(ChatEpochStore.service, account)),
        ]
        return parts.map { "\($0.0):\($0.1 ? "present" : "gone")" }.joined(separator: " ")
    }
}
#endif
