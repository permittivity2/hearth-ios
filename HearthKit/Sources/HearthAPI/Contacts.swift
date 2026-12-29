import Foundation

// The address book through the API (`docs/api.md`, "Contacts"; the suite's `docs/contacts.md`, "The JSON routes"):
// over CardDAV as the account on the suite's side, so a phone syncing the same book, the page and this app agree.

/// An email, a phone or a link of a card: the value and its kind (home, work, cell, ...).
public struct ContactValue: Codable, Sendable, Hashable {
    public var value: String
    public var type: String?
    @LooseBool public var pref: Bool
    /// Apple's own label (X-ABLabel) when a phone wrote one.
    public var label: String?
    public init(value: String, type: String? = nil, pref: Bool = false, label: String? = nil) {
        self.value = value; self.type = type; self.pref = pref; self.label = label
    }
}

public struct ContactAddress: Codable, Sendable, Hashable {
    public var type: String?
    public var pobox: String?
    public var ext: String?
    public var street: String?
    public var city: String?
    public var region: String?
    public var code: String?
    public var country: String?
    /// The whole address as one text, when the suite gives it.
    public var text: String?
    public init(type: String? = nil, street: String? = nil, city: String? = nil, region: String? = nil, code: String? = nil, country: String? = nil) {
        self.type = type; self.street = street; self.city = city; self.region = region; self.code = code; self.country = country
    }

    /// The lines as an envelope has them (street, then "city region code", then the country).
    public var lines: [String] {
        let cityLine = [city, region, code].compactMap { $0?.trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
        let all = [pobox, ext, street].compactMap { $0?.trimmed } + [cityLine, country?.trimmed ?? ""]
        let out = all.flatMap { $0.components(separatedBy: "\n") }.map(\.trimmed).filter { !$0.isEmpty }
        if out.isEmpty, let t = text?.trimmed, !t.isEmpty { return t.components(separatedBy: "\n") }
        return out
    }
    public var oneLine: String { lines.joined(separator: ", ") }
    public var isEmpty: Bool { lines.isEmpty }
}

public struct ContactName: Codable, Sendable, Hashable {
    public var family: String?
    public var given: String?
    public var additional: String?
    public var prefix: String?
    public var suffix: String?
    public init(family: String? = nil, given: String? = nil, additional: String? = nil, prefix: String? = nil, suffix: String? = nil) {
        self.family = family; self.given = given; self.additional = additional; self.prefix = prefix; self.suffix = suffix
    }
}

/// A card: a row of the list (a summary) or the whole card (`contacts-get`), one type for both -- the whole card's
/// fields are nil in a summary.
public struct Contact: Codable, Sendable, Hashable, Identifiable {
    public var uid: String
    public var name: String?
    public var email: String?
    public var tel: String?
    public var emails: [ContactValue]?
    public var tels: [ContactValue]?
    public var org: String?
    public var title: String?
    public var nickname: String?
    @LooseBool public var starred: Bool
    public var labels: [String]?
    /// As the card has it: `1980-04-02`, `--04-02` (no year) or empty.
    public var birthday: String?
    @LooseBool public var hasPhoto: Bool
    public var book: String?
    public var updated: String?
    public var etag: String?
    // the whole card
    public var n: ContactName?
    public var orgUnits: [String]?
    public var urls: [ContactValue]?
    public var addresses: [ContactAddress]?
    public var note: String?
    /// When the card went to the trash (a row of `contacts-trash`).
    public var trashed: String?

    public var id: String { uid }

    public init(uid: String, name: String? = nil, emails: [ContactValue] = [], tels: [ContactValue] = [], org: String? = nil,
                starred: Bool = false, labels: [String] = [], birthday: String? = nil) {
        self.uid = uid; self.name = name; self.emails = emails; self.tels = tels; self.org = org
        self.starred = starred; self.labels = labels; self.birthday = birthday
        self.hasPhoto = false
        self.email = emails.first?.value; self.tel = tels.first?.value
    }

    /// What the list shows: the name, else the company, else the first address or number.
    public var displayName: String {
        for s in [name, org, email ?? emails?.first?.value, tel ?? tels?.first?.value] {
            if let s = s?.trimmed, !s.isEmpty { return s }
        }
        return String(localized: "(no name)")
    }

    /// The key the list is sorted and indexed by: the family name first when the card has the parts.
    public var sortKey: String {
        if let f = n?.family?.trimmed, !f.isEmpty { return (f + " " + (n?.given ?? "")).lowercased() }
        return displayName.lowercased()
    }

    /// The section letter: A-Z, else `#`.
    public var indexLetter: String {
        let first = displayName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).uppercased().first
        guard let c = first, c.isLetter, c.isASCII else { return "#" }
        return String(c)
    }

    public var allEmails: [ContactValue] {
        if let e = emails, !e.isEmpty { return e }
        return email.map { [ContactValue(value: $0)] } ?? []
    }
    public var allTels: [ContactValue] {
        if let t = tels, !t.isEmpty { return t }
        return tel.map { [ContactValue(value: $0)] } ?? []
    }

    /// Whether `q` finds this card: the name, nickname, company, title, emails, labels and notes by words; phone numbers
    /// by their digits (three or more), as the suite's own search does.
    public func matches(_ q: String) -> Bool {
        let query = q.trimmed
        if query.isEmpty { return true }
        let hay = ([name, nickname, org, title, note] + allEmails.map(\.value) + allTels.map(\.value) + (labels ?? []).map(Optional.some))
            .compactMap { $0 }.joined(separator: "\n")
        let folded = { (s: String) in s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current) }
        if folded(hay).contains(folded(query)) { return true }
        let digits = query.filter(\.isNumber)
        if digits.count >= 3, allTels.contains(where: { $0.value.filter(\.isNumber).contains(digits) }) { return true }
        return false
    }

    /// The birthday as month and day (and the year when the card has one).
    public var birthdayParts: (year: Int?, month: Int, day: Int)? {
        guard let b = birthday?.trimmed, !b.isEmpty else { return nil }
        let digits = b.replacingOccurrences(of: "-", with: "")
        if b.hasPrefix("--"), digits.count == 4, let m = Int(digits.prefix(2)), let d = Int(digits.suffix(2)) { return (nil, m, d) }
        if digits.count >= 8, let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)), let d = Int(digits.dropFirst(6).prefix(2)) {
            return (y, m, d)
        }
        return nil
    }
}

public struct ContactPage: Codable, Sendable, Hashable {
    public var items: [Contact]
    public var total: Int?
    public var offset: Int?
    public var limit: Int?
    public var next: Int?
}

public struct ContactLabel: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var count: Int?
    public var id: String { name }
    public init(name: String, count: Int? = nil) { self.name = name; self.count = count }
}

struct ContactLabelList: Codable, Sendable { var items: [ContactLabel] }

public struct ContactTrash: Codable, Sendable, Hashable {
    public var items: [Contact]
    public var total: Int?
    public var days: Int?
}

public struct ContactStarResult: Codable, Sendable, Hashable {
    public var uid: String
    @LooseBool public var starred: Bool
    public var etag: String?
}

/// The fields of a new card, or the changed fields of a PATCH: a key left nil is not sent (the suite keeps it); a list
/// given replaces its list. `etag` refuses a change over a phone's (409 with the stored card).
public struct ContactInput: Codable, Sendable, Hashable {
    public var given: String?
    public var family: String?
    public var prefix: String?
    public var additional: String?
    public var suffix: String?
    /// The name as one piece (when no parts are given).
    public var name: String?
    public var nickname: String?
    public var org: String?
    public var title: String?
    public var birthday: String?
    public var note: String?
    public var emails: [ContactValue]?
    public var tels: [ContactValue]?
    public var urls: [ContactValue]?
    public var addresses: [ContactAddress]?
    public var labels: [String]?
    public var starred: Bool?
    public var etag: String?

    public init() {}

    public var isEmpty: Bool { withEtag(nil) == ContactInput() }
    public func withEtag(_ e: String?) -> ContactInput { var c = self; c.etag = e; return c }

    /// The fields of `edited` that differ from `original` (a PATCH sends only what changed, so a phone's own fields --
    /// Apple's labels on an address, say -- stay as they are); every field for a new card.
    public static func changes(from original: Contact?, to edited: ContactForm) -> ContactInput {
        var i = ContactInput()
        let o = original.map(ContactForm.init(contact:))
        func changed<T: Equatable>(_ k: KeyPath<ContactForm, T>) -> Bool { o == nil || o![keyPath: k] != edited[keyPath: k] }
        func text(_ s: String) -> String { s.trimmed }
        if changed(\.given) { i.given = text(edited.given) }
        if changed(\.family) { i.family = text(edited.family) }
        if changed(\.nickname) { i.nickname = text(edited.nickname) }
        if changed(\.org) { i.org = text(edited.org) }
        if changed(\.title) { i.title = text(edited.title) }
        if changed(\.birthday) { i.birthday = text(edited.birthday) }
        if changed(\.note) { i.note = edited.note.trimmingCharacters(in: .whitespacesAndNewlines) }
        if changed(\.emails) { i.emails = edited.emails.filter { !$0.value.trimmed.isEmpty }.map { ContactValue(value: $0.value.trimmed, type: $0.type, pref: $0.pref) } }
        if changed(\.tels) { i.tels = edited.tels.filter { !$0.value.trimmed.isEmpty }.map { ContactValue(value: $0.value.trimmed, type: $0.type, pref: $0.pref) } }
        if changed(\.addresses) { i.addresses = edited.addresses.filter { !$0.isEmpty } }
        if changed(\.labels) { i.labels = edited.labels }
        if changed(\.starred), original == nil || edited.starred != (original?.starred ?? false) { i.starred = edited.starred }
        // the parts carry the name; a card with no parts at all but a name typed keeps it as one piece
        if original == nil, edited.given.trimmed.isEmpty, edited.family.trimmed.isEmpty { i.given = nil; i.family = nil }
        return i
    }
}

/// What the edit form holds (plain values, each list with its kinds).
public struct ContactForm: Sendable, Hashable {
    public var given = ""
    public var family = ""
    public var nickname = ""
    public var org = ""
    public var title = ""
    public var birthday = ""
    public var note = ""
    public var emails: [ContactValue] = []
    public var tels: [ContactValue] = []
    public var addresses: [ContactAddress] = []
    public var labels: [String] = []
    public var starred = false

    public init() {}

    public init(contact c: Contact) {
        given = c.n?.given ?? ""
        family = c.n?.family ?? ""
        if given.isEmpty && family.isEmpty, let name = c.name, c.org != name {
            // a card with FN only: split it as a person would read it
            let parts = name.split(separator: " ").map(String.init)
            given = parts.dropLast().joined(separator: " ")
            family = parts.last ?? ""
            if given.isEmpty { given = family; family = "" }
        }
        nickname = c.nickname ?? ""
        org = c.org ?? ""
        title = c.title ?? ""
        birthday = c.birthday ?? ""
        note = c.note ?? ""
        emails = c.allEmails.map { ContactValue(value: $0.value, type: $0.type, pref: $0.pref) }
        tels = c.allTels.map { ContactValue(value: $0.value, type: $0.type, pref: $0.pref) }
        addresses = (c.addresses ?? []).map { a in
            var x = ContactAddress(type: a.type, street: a.street, city: a.city, region: a.region, code: a.code, country: a.country)
            x.pobox = a.pobox; x.ext = a.ext
            return x
        }
        labels = c.labels ?? []
        starred = c.starred
    }

    /// A name to show while the suite has not answered (an edit waiting in the outbox).
    public var displayName: String {
        let n = [given.trimmed, family.trimmed].filter { !$0.isEmpty }.joined(separator: " ")
        return n.isEmpty ? (org.trimmed.isEmpty ? (emails.first?.value ?? tels.first?.value ?? "") : org.trimmed) : n
    }

    public var isBlank: Bool {
        displayName.trimmed.isEmpty && nickname.trimmed.isEmpty && note.trimmed.isEmpty
    }
}

/// The kinds the suite knows (anything else is written as `other`).
public enum ContactKinds {
    public static let email = ["home", "work", "other"]
    public static let tel = ["cell", "home", "work", "main", "fax", "pager", "other"]
    public static let address = ["home", "work", "other"]

    public static func title(_ kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "cell": String(localized: "mobile")
        case "home": String(localized: "home")
        case "work": String(localized: "work")
        case "main": String(localized: "main")
        case "fax": String(localized: "fax")
        case "pager": String(localized: "pager")
        case "": String(localized: "other")
        default: kind!.lowercased()
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension AbilityIndex {
    /// The address book: the list and a card (`contacts-list`, `contacts-get`; since hearthd 0.97.0).
    public var hasContacts: Bool { hasAll("contacts-list", "contacts-get") }
    public var canEditContacts: Bool { hasAll("contacts-create", "contacts-update", "contacts-delete") }
}

extension SuiteAPI {
    /// One path segment as it is: `Suite.api` sets the path through URLComponents, which spells out what a path may not hold
    /// (`%`, `?`, `#`, a space); a uid or a file never holds `/` (the suite refuses one that does).
    static func seg(_ s: String) -> String { s }

    /// contacts-list: one page of the list, searched and filtered as the suite's page is.
    public func contactsList(q: String? = nil, label: String? = nil, starred: Bool = false, limit: Int = 500, offset: Int = 0) async throws -> ContactPage {
        var query = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        if let q, !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        if let label, !label.isEmpty { query.append(URLQueryItem(name: "label", value: label)) }
        if starred { query.append(URLQueryItem(name: "starred", value: "1")) }
        return try await client.get("/api/v1/contacts", query: query)
    }

    /// Every card, page after page (the list on the device is the whole address book, searched there at once).
    public func contactsAll(pageSize: Int = 500) async throws -> [Contact] {
        var out: [Contact] = []
        var offset = 0
        for _ in 0..<200 {
            let page = try await contactsList(limit: pageSize, offset: offset)
            out += page.items
            guard let next = page.next, next > offset else { break }
            offset = next
        }
        return out
    }

    public func contact(uid: String) async throws -> Contact {
        try await client.get("/api/v1/contacts/\(Self.seg(uid))")
    }

    public func contactCreate(_ input: ContactInput) async throws -> Contact {
        try await client.send("POST", "/api/v1/contacts", body: input)
    }

    public func contactUpdate(uid: String, _ input: ContactInput) async throws -> Contact {
        try await client.send("PATCH", "/api/v1/contacts/\(Self.seg(uid))", body: input)
    }

    /// contacts-delete: to the Trash book (`contacts-restore` brings it back).
    public func contactDelete(uid: String) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/contacts/\(Self.seg(uid))")
    }

    public func contactsTrash() async throws -> ContactTrash { try await client.get("/api/v1/contacts/trash") }

    public func contactRestore(uid: String) async throws -> Contact {
        try await client.send("POST", "/api/v1/contacts/\(Self.seg(uid))/restore")
    }

    public func contactLabels() async throws -> [ContactLabel] {
        try await client.get("/api/v1/contacts/labels", as: ContactLabelList.self).items
    }

    public func contactStar(uid: String, on: Bool) async throws -> ContactStarResult {
        try await client.send(on ? "POST" : "DELETE", "/api/v1/contacts/\(Self.seg(uid))/star")
    }

    // MARK: the photo and the trash for good (hearthd 0.120.0)

    /// contacts-photo: the image's bytes and type; nil when the card has none (404).
    public func contactPhoto(uid: String) async throws -> (data: Data, type: String?)? {
        var r = client.request("GET", "/api/v1/contacts/\(Self.seg(uid))/photo")
        r.setValue("image/*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await client.perform(r)
            return (data, response.value(forHTTPHeaderField: "Content-Type"))
        } catch let e as APIError where e.status == 404 { return nil }
    }

    /// contacts-set-photo: the image as the body with its type (2 MB at most; JPEG, PNG, GIF or WebP).
    public func contactSetPhoto(uid: String, data: Data, mimeType: String) async throws {
        var r = client.request("PUT", "/api/v1/contacts/\(Self.seg(uid))/photo")
        r.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        r.httpBody = data
        _ = try await client.perform(r)
    }

    public func contactRemovePhoto(uid: String) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/contacts/\(Self.seg(uid))/photo")
    }

    /// contacts-empty-trash: every card of the trash deleted from the server.
    public func contactsEmptyTrash() async throws -> ContactsEmptied {
        struct Body: Encodable { let confirm: Bool }
        return try await client.send("POST", "/api/v1/contacts/trash/empty", body: Body(confirm: true))
    }

    /// contacts-destroy: one card of the trash, for good.
    public func contactDestroy(uid: String) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/contacts/trash/\(Self.seg(uid))", query: [URLQueryItem(name: "confirm", value: "true")])
    }
}

public struct ContactsEmptied: Codable, Sendable, Hashable {
    public var deleted: JSONValue?
    public var failed: JSONValue?
    public var deletedCount: Int { InvitationsSent.count(deleted) }
    public var failedCount: Int { InvitationsSent.count(failed) }
}

extension AbilityIndex {
    public var hasContactPhotos: Bool { hasAll("contacts-photo", "contacts-set-photo", "contacts-remove-photo") }
    public var canEmptyContactsTrash: Bool { hasAll("contacts-empty-trash", "contacts-destroy") }
}
