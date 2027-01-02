import Foundation
import Security
import HearthEntry

/// The phone's clocks for the Entry Code: the wall clock, a monotonic clock that keeps counting while the phone sleeps
/// (`CLOCK_MONOTONIC`: a set-back wall clock cannot stretch a wait or keep the app open), and an id that changes at every
/// restart of the phone (`kern.bootsessionuuid`; in the Simulator the Simulator's own launchd too, so its restart counts).
struct SystemEntryClock: EntryClock {
    func wall() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    func mono() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }
    func boot() -> String { BootId.current }
}

enum BootId {
    static let current: String = {
        var id = sysctlString("kern.bootsessionuuid").map { "bs:" + $0 } ?? bootTime().map { "bt:\($0)" } ?? "unknown"
        #if targetEnvironment(simulator)
        let pp = getppid()
        id += ":sim:\(pp):\(startTime(of: pp))"
        #endif
        return id
    }()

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

/// The Entry Code's record (a salted hash, the wait, the timeout: never the code) in a Keychain item of its own, this
/// device only and readable after the first unlock (a background check has to know whether the app asks for it).
final class KeychainEntryStorage: EntryStorage {
    static var service: String { AppConfig.bundleId + ".entry" }
    private let account = "entry"
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    func load() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    func save(_ data: Data) {
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func remove() { SecItemDelete(query as CFDictionary) }

    /// A fresh install's state (the UI tests' reset).
    static func eraseAll() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }
}
