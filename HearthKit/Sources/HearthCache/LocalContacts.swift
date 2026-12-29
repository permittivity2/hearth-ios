import Foundation
import HearthAPI

/// Contacts imported from this phone's own address book (Settings of Contacts, "Import from this phone"). They are
/// kept ONLY on this device, in a file of their own per account -- apart from the suite's copy and from the queue of
/// changes, so nothing ever sends them: syncing contacts to the server will need an encrypted account.
public struct LocalContact: Codable, Sendable, Hashable, Identifiable {
    /// The phone's own identifier of the card (re-importing replaces, never doubles).
    public var id: String
    public var name: String
    public var org: String?
    public var emails: [String]
    public var phones: [String]
    public var note: String?
    public init(id: String, name: String, org: String? = nil, emails: [String] = [], phones: [String] = [], note: String? = nil) {
        self.id = id; self.name = name; self.org = org; self.emails = emails; self.phones = phones; self.note = note
    }

    public var displayName: String {
        for s in [name, org ?? "", emails.first ?? "", phones.first ?? ""] where !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        return String(localized: "(no name)")
    }

    public func matches(_ q: String) -> Bool {
        let t = q.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty { return true }
        if ([name, org ?? "", note ?? ""] + emails).contains(where: { $0.lowercased().contains(t) }) { return true }
        let digits = t.filter(\.isNumber)
        return digits.count >= 3 && phones.contains { $0.filter(\.isNumber).contains(digits) }
    }
}

public struct LocalContactsStore: Sendable {
    public let account: String
    public let folder: URL

    public static var defaultFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OnThisPhoneOnly", isDirectory: true)
    }

    public init(account: String, folder: URL = LocalContactsStore.defaultFolder) { self.account = account; self.folder = folder }

    var file: URL {
        let safe = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return folder.appendingPathComponent("contacts-\(safe).json")
    }

    public func load() -> [LocalContact] {
        guard let d = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([LocalContact].self, from: d) else { return [] }
        return list
    }

    /// Adds the imported cards, replacing those imported before (by the phone's identifier); sorted by name.
    @discardableResult
    public func merge(_ imported: [LocalContact]) throws -> [LocalContact] {
        var byId = Dictionary(load().map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        for c in imported { byId[c.id] = c }
        let list = byId.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // stays on the device: kept out of backups too, and protected while the phone is locked
        var f = file
        #if os(iOS)
        try JSONEncoder().encode(list).write(to: f, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(list).write(to: f, options: [.atomic])
        #endif
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? f.setResourceValues(rv)
        return list
    }

    /// Every imported card of this account gone from the device.
    public func removeAll() { try? FileManager.default.removeItem(at: file) }
}
