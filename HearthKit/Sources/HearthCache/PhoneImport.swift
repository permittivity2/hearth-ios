import Foundation
import CryptoKit
import HearthAPI

/// One card of the phone's address book as the import reads it (CNContact on the phone; made-up ones in the tests).
public struct PhoneCard: Sendable, Hashable, Identifiable {
    /// The phone's own identifier of the card (CNContact.identifier): the import's key.
    public var id: String
    public var given = ""
    public var family = ""
    public var middle = ""
    public var prefix = ""
    public var suffix = ""
    public var nickname = ""
    public var org = ""
    public var title = ""
    public var emails: [ContactValue] = []
    public var tels: [ContactValue] = []
    public var urls: [ContactValue] = []
    public var addresses: [ContactAddress] = []
    /// YYYY-MM-DD, or --MM-DD without the year.
    public var birthday: String?
    /// The phone's container (an account: iCloud, Google, Exchange, the phone itself).
    public var container: String?
    /// JPEG or PNG; sent only when the person chose photos.
    public var photo: Data?

    public init(id: String, given: String = "", family: String = "", org: String = "", emails: [ContactValue] = [], tels: [ContactValue] = [], container: String? = nil) {
        self.id = id; self.given = given; self.family = family; self.org = org; self.emails = emails; self.tels = tels; self.container = container
    }

    public var displayName: String {
        let n = [prefix, given, middle, family, suffix].filter { !$0.isEmpty }.joined(separator: " ")
        for s in [n, nickname, org, emails.first?.value ?? "", tels.first?.value ?? ""] where !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        return String(localized: "(no name)")
    }

    /// Anything the suite would keep: a name, a company, an address or a number.
    public var isUsable: Bool {
        !(given + family + middle + nickname + org).trimmingCharacters(in: .whitespaces).isEmpty || !emails.isEmpty || !tels.isEmpty
    }

    public func matches(_ q: String) -> Bool {
        let t = RecipientSuggester.fold(q)
        if t.isEmpty { return true }
        let hay = ([displayName, org, nickname] + emails.map(\.value)).map(RecipientSuggester.fold)
        if hay.contains(where: { $0.contains(t) }) { return true }
        let digits = t.filter(\.isNumber)
        return digits.count >= 3 && tels.contains { $0.value.filter(\.isNumber).contains(digits) }
    }
}

/// The import of the phone's contacts into the Hearth address book (`contacts-import`, then `contacts-update` for a
/// card that changed since): idempotent by a UID made from the phone's identifier, so importing again updates.
public enum PhoneImport {
    /// The card's UID in the Hearth address book: the same for the same phone card, every time.
    public static func uid(for identifier: String) -> String {
        let h = SHA256.hash(data: Data(identifier.utf8)).map { String(format: "%02x", $0) }.joined()
        return "ios-" + h.prefix(32)
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
    }

    static func typeParam(_ t: String?) -> String {
        guard let t = t?.trimmingCharacters(in: .whitespaces).lowercased(), !t.isEmpty, t.allSatisfy({ $0.isLetter || $0 == "-" }) else { return "" }
        return ";TYPE=" + t.uppercased()
    }

    /// The card as vCard 3.0 text (CRLF), its UID from `uid(for:)`; the photo only when asked.
    public static func vcard(_ c: PhoneCard, photos: Bool = false) -> String {
        var l = ["BEGIN:VCARD", "VERSION:3.0", "UID:" + uid(for: c.id), "FN:" + esc(c.displayName),
                 "N:" + [c.family, c.given, c.middle, c.prefix, c.suffix].map(esc).joined(separator: ";")]
        if !c.nickname.isEmpty { l.append("NICKNAME:" + esc(c.nickname)) }
        if !c.org.isEmpty { l.append("ORG:" + esc(c.org)) }
        if !c.title.isEmpty { l.append("TITLE:" + esc(c.title)) }
        for e in c.emails { l.append("EMAIL" + typeParam(e.type) + ":" + esc(e.value)) }
        for t in c.tels { l.append("TEL" + typeParam(t.type) + ":" + esc(t.value)) }
        for u in c.urls { l.append("URL:" + esc(u.value)) }
        for a in c.addresses {
            l.append("ADR" + typeParam(a.type) + ":" + ["", "", a.street ?? "", a.city ?? "", a.region ?? "", a.code ?? "", a.country ?? ""].map(esc).joined(separator: ";"))
        }
        if let b = c.birthday, !b.isEmpty { l.append("BDAY:" + b) }
        if photos, let p = c.photo, !p.isEmpty {
            let png = p.starts(with: [0x89, 0x50, 0x4E, 0x47])
            l.append("PHOTO;ENCODING=b;TYPE=" + (png ? "PNG" : "JPEG") + ":" + p.base64EncodedString())
        }
        l.append("END:VCARD")
        return l.joined(separator: "\r\n") + "\r\n"
    }

    /// What the card holds, as one hash: a change on the phone means a new fingerprint (and an update).
    public static func fingerprint(_ c: PhoneCard, photos: Bool = false) -> String {
        var s = vcard(c, photos: photos)
        if !photos, let p = c.photo { s += "photo:" + String(p.count) } else if !photos { s += "photo:none" }
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Every field of the card, for `contacts-update` (the phone's version of an imported card wins).
    public static func input(_ c: PhoneCard) -> ContactInput {
        var i = ContactInput()
        i.given = c.given; i.family = c.family; i.additional = c.middle; i.prefix = c.prefix; i.suffix = c.suffix
        i.nickname = c.nickname; i.org = c.org; i.title = c.title
        i.emails = c.emails; i.tels = c.tels; i.urls = c.urls; i.addresses = c.addresses
        i.birthday = c.birthday ?? ""
        return i
    }

    /// What an import would do: cards never sent (`new`), cards sent before that changed on the phone (`changed`), and
    /// how many are as they were sent.
    public struct Plan: Sendable, Equatable {
        public var new: [PhoneCard] = []
        public var changed: [PhoneCard] = []
        public var unchanged = 0
        public var total: Int { new.count + changed.count + unchanged }
    }

    public static func plan(_ cards: [PhoneCard], ledger: [String: String], photos: Bool = false) -> Plan {
        var p = Plan()
        for c in cards where c.isUsable {
            let u = uid(for: c.id)
            guard let was = ledger[u] else { p.new.append(c); continue }
            if was == fingerprint(c, photos: photos) { p.unchanged += 1 } else { p.changed.append(c) }
        }
        return p
    }

    public struct Progress: Sendable, Equatable {
        public var done = 0
        public var total = 0
        public var added = 0
        public var updated = 0
        public var existed = 0
        public var failed = 0
        public var unchanged = 0
        public var cancelled = false
        public init(total: Int = 0) { self.total = total }
    }

    /// Sends the plan: new cards as vCards to `contacts-import`, `batch` at a time; changed ones one by one to
    /// `contacts-update` (one the suite no longer has goes in again through the import). The ledger is written after
    /// every batch, so a cancelled or interrupted import goes on where it stopped the next time.
    public static func run(_ plan: Plan, api: SuiteAPI, ledger: ImportLedger, photos: Bool = false, batch: Int = 100,
                           progress: @Sendable (Progress) -> Void = { _ in }) async throws -> Progress {
        var p = Progress(total: plan.new.count + plan.changed.count)
        p.unchanged = plan.unchanged
        progress(p)
        var again: [PhoneCard] = []
        for c in plan.changed {
            if Task.isCancelled { p.cancelled = true; return p }
            do {
                _ = try await api.contactUpdate(uid: uid(for: c.id), input(c))
                try ledger.record([uid(for: c.id): fingerprint(c, photos: photos)])
                p.updated += 1
                p.done += 1
            } catch let e as APIError where e.status == 404 {
                // gone from the suite (deleted for good): it goes in again with the new ones
                again.append(c)
            } catch {
                p.failed += 1
                p.done += 1
            }
            progress(p)
        }
        let toImport = plan.new + again
        var i = 0
        while i < toImport.count {
            if Task.isCancelled { p.cancelled = true; return p }
            let chunk = Array(toImport[i..<min(i + batch, toImport.count)])
            let text = chunk.map { vcard($0, photos: photos) }.joined()
            let r = try await api.contactsImport(text: text, name: "phone.vcf")
            try ledger.record(Dictionary(chunk.map { (uid(for: $0.id), fingerprint($0, photos: photos)) }, uniquingKeysWith: { _, b in b }))
            p.added += r.added ?? 0
            p.existed += r.existed ?? 0
            p.failed += r.failed ?? 0
            p.done += chunk.count
            progress(p)
            i += batch
        }
        return p
    }
}

/// What was sent, per account: the card's UID -> the fingerprint sent. On the device only (hashes, nothing readable),
/// written after every batch.
public struct ImportLedger: Sendable {
    public let account: String
    public let folder: URL

    public static var defaultFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PhoneImport", isDirectory: true)
    }

    public init(account: String, folder: URL = ImportLedger.defaultFolder) { self.account = account; self.folder = folder }

    var file: URL {
        let safe = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return folder.appendingPathComponent("sent-\(safe).json")
    }

    public func load() -> [String: String] {
        guard let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: String].self, from: d) else { return [:] }
        return m
    }

    public func record(_ sent: [String: String]) throws {
        var m = load()
        for (k, v) in sent { m[k] = v }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(m).write(to: file, options: [.atomic])
    }

    public func removeAll() { try? FileManager.default.removeItem(at: file) }
}

/// contacts-import's answer.
public struct ContactsImportResult: Codable, Sendable, Hashable {
    @LooseBool public var ok: Bool
    public var cards: Int?
    public var added: Int?
    public var existed: Int?
    public var failed: Int?
}

extension SuiteAPI {
    /// contacts-import: vCard text into the first address book; a card already there (the same UID) is left alone.
    public func contactsImport(text: String, name: String = "contacts.vcf") async throws -> ContactsImportResult {
        struct Body: Encodable { let text: String; let name: String }
        return try await client.send("POST", "/api/v1/contacts/import", body: Body(text: text, name: name))
    }
}

extension LocalContact {
    /// A contact of the retired "On this phone only" list, as a card to upload.
    public var asPhoneCard: PhoneCard {
        var c = PhoneCard(id: id, org: org ?? "", emails: emails.map { ContactValue(value: $0) }, tels: phones.map { ContactValue(value: $0) })
        let parts = name.split(separator: " ", maxSplits: 1).map(String.init)
        c.given = parts.first ?? ""
        c.family = parts.count > 1 ? parts[1] : ""
        return c
    }
}
