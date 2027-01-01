import Foundation
import Security
import CryptoKit
import HearthChat
import HearthChatKit

/// The phone's half of the chat store's key (hearth-chat-core's `DeviceSecret`, `docs/mobile-bindings.md` in the
/// core): 32 random bytes made once per account on this phone, kept in a Keychain item that never leaves it
/// (`WhenUnlockedThisDeviceOnly`, never synchronised to iCloud) -- **encrypted to a Secure Enclave P-256 key**
/// (ECIES, `SecKeyCreateEncryptedData`) wherever the phone has one, so a copy of the Keychain alone cannot answer. `mix`
/// decrypts it inside this call, answers HMAC-SHA-256(challenge) under it, and overwrites the plain bytes.
///
/// Where there is no Secure Enclave (the Simulator) the item holds the 32 bytes unencrypted, still
/// `WhenUnlockedThisDeviceOnly`; `ChatSecurityFacts` says which. Losing the item (the app deleted, the Keychain reset, a
/// backup restored onto another phone) makes the store unreadable: that is the point.
final class EnclaveSecret: DeviceSecret, @unchecked Sendable {
    let account: String
    private let lock = NSLock()
    private var mayCreate = false
    /// The reason `mix` answers when the store exists but its Keychain secret does not (restored from a backup, the
    /// Keychain reset): never a fresh secret then -- every unlock would read as a wrong passcode (review 4, 6/8).
    static let goneReason = "this phone's key for chat is gone"

    /// Only first use makes a secret: around `ChatStore.create` (after the old item, if any, was erased: a fresh
    /// store gets a fresh secret, never one an earlier install left in the Keychain).
    func creating<T>(_ f: () throws -> T) rethrows -> T {
        lock.lock(); mayCreate = true; lock.unlock()
        defer { lock.lock(); mayCreate = false; lock.unlock() }
        return try f()
    }
    static var service: String { AppConfig.bundleId + ".chat-secret" }
    static func keyTag(_ account: String) -> Data { Data((AppConfig.bundleId + ".chat-enclave." + account).utf8) }

    init(account: String) { self.account = account }

    /// Whether this phone wraps the secret with its Secure Enclave.
    static var enclave: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return SecureEnclave.isAvailable
        #endif
    }

    func mix(challenge: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        var secret = try loadOrCreate()
        defer { secret.withUnsafeMutableBytes { p in if let b = p.baseAddress { _ = memset_s(b, p.count, 0, p.count) } } }
        return Data(HMAC<SHA256>.authenticationCode(for: challenge, using: SymmetricKey(data: secret)))
    }

    // MARK: the Keychain item: one byte saying how it is kept (1 = sealed to the enclave key, 0 = plain), then the bytes

    private func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    private func loadOrCreate() throws -> Data {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecSuccess, let stored = out as? Data, let first = stored.first {
            let body = stored.dropFirst()
            if first == 1 { return try unseal(Data(body)) }
            return Data(body)
        }
        guard st == errSecItemNotFound else { throw PlatformError.Failed(reason: "the Keychain answered \(st)") }
        guard mayCreate else { throw PlatformError.Failed(reason: Self.goneReason) }
        var fresh = Data(count: 32)
        let r = fresh.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard r == errSecSuccess else { throw PlatformError.Failed(reason: "no random bytes") }
        let stored: Data = Self.enclave ? Data([1]) + (try seal(fresh)) : Data([0]) + fresh
        var add = query()
        add[kSecValueData as String] = stored
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let a = SecItemAdd(add as CFDictionary, nil)
        guard a == errSecSuccess else { throw PlatformError.Failed(reason: "the Keychain refused the secret (\(a))") }
        return fresh
    }

    private func enclaveKey(create: Bool) throws -> SecKey {
        let tag = Self.keyTag(account)
        let find: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag,
                                   kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecReturnRef as String: true]
        var ref: CFTypeRef?
        if SecItemCopyMatching(find as CFDictionary, &ref) == errSecSuccess, let k = ref { return k as! SecKey }
        guard create else { throw PlatformError.Failed(reason: Self.goneReason) }
        var e: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &e) else {
            throw PlatformError.Failed(reason: "no access control for the enclave key")
        }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true, kSecAttrApplicationTag as String: tag, kSecAttrAccessControl as String: ac],
        ]
        guard let k = SecKeyCreateRandomKey(attrs as CFDictionary, &e) else { throw PlatformError.Failed(reason: "the Secure Enclave made no key") }
        return k
    }

    private func seal(_ plain: Data) throws -> Data {
        let key = try enclaveKey(create: true)
        guard let pub = SecKeyCopyPublicKey(key) else { throw PlatformError.Failed(reason: "no public half of the enclave key") }
        var e: Unmanaged<CFError>?
        guard let c = SecKeyCreateEncryptedData(pub, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM, plain as CFData, &e) else {
            throw PlatformError.Failed(reason: "the enclave key did not encrypt")
        }
        return c as Data
    }

    private func unseal(_ sealed: Data) throws -> Data {
        let key = try enclaveKey(create: false)
        var e: Unmanaged<CFError>?
        guard let p = SecKeyCreateDecryptedData(key, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM, sealed as CFData, &e) else {
            throw PlatformError.Failed(reason: "the Secure Enclave did not decrypt the chat secret")
        }
        return p as Data
    }

    /// Chat forgotten on this phone: the secret and the enclave key go too.
    static func erase(account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        let k: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: keyTag(account)]
        SecItemDelete(k as CFDictionary)
    }
}

/// The core's `BootIdProvider`: an id that stays while the phone is up and changes at every restart, so a daily or
/// weekly unlock never outlives a restart (Gardner's rule: the passcode always after a restart). `kern.bootsessionuuid`,
/// else the boot time. In the Simulator those are the Mac's, so the Simulator's own launchd (its process and start
/// time) is added: a reboot of the Simulator then counts as a restart, as on a phone.
final class AppleBootId: BootIdProvider, @unchecked Sendable {
    func bootId() throws -> String {
        var id = Self.sysctlString("kern.bootsessionuuid").map { "bs:" + $0 } ?? Self.bootTime().map { "bt:\($0)" } ?? ""
        guard !id.isEmpty else { throw PlatformError.Failed(reason: "the phone did not say when it started") }
        #if targetEnvironment(simulator)
        let pp = getppid()
        id += ":sim:\(pp):\(Self.startTime(of: pp))"
        #endif
        return id
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
    }

    static func bootTime() -> Int? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Int(tv.tv_sec)
    }

    static func startTime(of pid: pid_t) -> Int {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        return Int(info.kp_proc.p_starttime.tv_sec)
    }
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

/// The core's `SessionKeys` (0.1.2): where the **session secret** of a cached unlock (the daily / weekly window) is
/// kept, outside the store file, so the window survives the app's process being ended (iOS ends a background app at
/// will) and nothing else does:
/// - one Keychain item per account and name (service `<bundle>.chat-session`, account `<account>|<name>`),
///   `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (readable only while the phone is unlocked, never backed up, never
///   synchronised), holding JSON `{boot, expires, secret}`: the boot id (`AppleBootId`) it was written in, the expiry
///   (now + the core's `ttlMs`: the window), the 32 bytes;
/// - `get` answers the secret only while the phone is on the SAME boot and before the expiry; otherwise it deletes
///   the item and answers nothing (so a restart, or the end of the window, always means the passcode);
/// - `remove` deletes it (Lock now, a new window, Forget).
/// The store binds the cached unlock to the boot id as well (the key derivation), so a copied item is useless after a
/// restart either way.
final class KeychainSessionKeys: SessionKeys, @unchecked Sendable {
    let account: String
    let boot: AppleBootId
    static var service: String { AppConfig.bundleId + ".chat-session" }
    init(account: String, boot: AppleBootId = AppleBootId()) { self.account = account; self.boot = boot }

    private struct Entry: Codable { var boot: String; var expires: Double; var secret: Data }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: "\(account)|\(name)", kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    func put(name: String, secret: Data, ttlMs: UInt64) throws {
        let e = Entry(boot: try boot.bootId(), expires: Date().timeIntervalSince1970 + Double(ttlMs) / 1000, secret: secret)
        guard let d = try? JSONEncoder().encode(e) else { throw PlatformError.Failed(reason: "the session secret could not be kept") }
        SecItemDelete(query(name) as CFDictionary)
        var add = query(name)
        add[kSecValueData as String] = d
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let st = SecItemAdd(add as CFDictionary, nil)
        guard st == errSecSuccess else { throw PlatformError.Failed(reason: "the Keychain refused the session secret (\(st))") }
    }

    func get(name: String) throws -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let e = try? JSONDecoder().decode(Entry.self, from: d) else { return nil }
        guard e.boot == (try? boot.bootId()), Date().timeIntervalSince1970 < e.expires else {
            SecItemDelete(query(name) as CFDictionary)
            return nil
        }
        return e.secret
    }

    func remove(name: String) throws { SecItemDelete(query(name) as CFDictionary) }

    static func erase(account: String) {
        // every name of the account (the account attribute starts with "<account>|")
        let all: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var out: CFTypeRef?
        guard SecItemCopyMatching(all as CFDictionary, &out) == errSecSuccess, let rows = out as? [[String: Any]] else { return }
        for r in rows {
            guard let a = r[kSecAttrAccount as String] as? String, a.hasPrefix(account + "|") else { continue }
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: a] as CFDictionary)
        }
    }
}

/// The core's `RollbackFloor` (0.1.2): the highest store generation this phone has seen, per account, in the
/// Keychain (this device only, after the first unlock). A store file older than it (a backup put back, a copy from
/// before) is refused as changed outside the app. Reset when the store is erased or made anew.
final class KeychainRollbackFloor: RollbackFloor, @unchecked Sendable {
    let account: String
    static var service: String { AppConfig.bundleId + ".chat-floor" }
    init(account: String) { self.account = account }
    private var q: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
    }
    func floor() throws -> UInt64 {
        var r = q
        r[kSecReturnData as String] = true
        r[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(r as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let s = String(data: d, encoding: .utf8), let n = UInt64(s) else { return 0 }
        return n
    }
    func setFloor(generation: UInt64) throws {
        guard generation > (try floor()) else { return }
        let d = Data(String(generation).utf8)
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: d] as CFDictionary) == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = d
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let st = SecItemAdd(add as CFDictionary, nil)
            guard st == errSecSuccess else { throw PlatformError.Failed(reason: "the Keychain refused the rollback floor (\(st))") }
        }
    }
    static func erase(account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
    }
}

#if DEBUG
/// `-HearthDemoChatProbe` (the UI tests): which of the phone's own chat items exist, as one line -- the reset screen
/// shows it so a test can see that the store file AND the Keychain items the core cannot reach (the device secret, the
/// hint, the recorded epoch, the rollback floor, the session secret) are gone.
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
            ("store", store), ("secret", has(EnclaveSecret.service, account)), ("hint", has(ChatHintStore.service, account)),
            ("epoch", has(ChatEpochStore.service, account)), ("floor", has(KeychainRollbackFloor.service, account)),
            ("session", has(KeychainSessionKeys.service, account + "|", prefix: true)),
        ]
        return parts.map { "\($0.0):\($0.1 ? "present" : "gone")" }.joined(separator: " ")
    }
}
#endif
