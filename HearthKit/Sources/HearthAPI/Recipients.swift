import Foundation

/// mail-recipients (hearthd 0.138.0, `GET /api/v1/mail/recipients?q=&limit=`): the suite's address book and the
/// people the account wrote to, for the compose's suggestions. Only what the person typed is sent.
public struct MailRecipient: Codable, Sendable, Hashable {
    public var name: String?
    public var address: String
    /// `contact` (the suite's address book) or `recent` (someone the account wrote to).
    public var source: String?
    /// When the account last wrote to the address (ISO 8601), for a recent one.
    public var lastUsed: String?
    public var contactId: String?
    public var label: String?
    /// How many times the account wrote to it, when the suite says.
    public var uses: Int?
    @LooseBool public var starred: Bool

    public init(name: String? = nil, address: String, source: String? = nil, lastUsed: String? = nil, contactId: String? = nil,
                label: String? = nil, uses: Int? = nil, starred: Bool = false) {
        self.name = name; self.address = address; self.source = source; self.lastUsed = lastUsed
        self.contactId = contactId; self.label = label; self.uses = uses; self.starred = starred
    }

    enum CodingKeys: String, CodingKey { case name, address, source, lastUsed, contactId, label, uses, count, starred, favorite }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        address = try c.decode(String.self, forKey: .address)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        lastUsed = try? c.decodeIfPresent(String.self, forKey: .lastUsed)
        // a contact's id may come as a number or a string
        if let s = try? c.decodeIfPresent(String.self, forKey: .contactId) { contactId = s }
        else if let n = try? c.decodeIfPresent(Int64.self, forKey: .contactId) { contactId = String(n) }
        label = try? c.decodeIfPresent(String.self, forKey: .label)
        uses = (try? c.decodeIfPresent(Int.self, forKey: .uses)) ?? (try? c.decodeIfPresent(Int.self, forKey: .count))
        // `favorite`: a starred card of the address book (hearthd 0.138.0); `starred` read too
        starred = ((try? c.decodeIfPresent(LooseBool.self, forKey: .favorite))?.wrappedValue ?? false)
            || ((try? c.decodeIfPresent(LooseBool.self, forKey: .starred))?.wrappedValue ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(address, forKey: .address)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(lastUsed, forKey: .lastUsed)
        try c.encodeIfPresent(contactId, forKey: .contactId)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(uses, forKey: .uses)
        try c.encode(starred, forKey: .favorite)
    }
}

public struct MailRecipientList: Codable, Sendable, Hashable {
    public var items: [MailRecipient]
    public var total: Int?
    public var q: String?
    public init(items: [MailRecipient], total: Int? = nil, q: String? = nil) { self.items = items; self.total = total; self.q = q }
}

extension AbilityIndex {
    /// The suite answers the compose's suggestions itself (mail-recipients); else the app asks contacts-list and reads
    /// its own copy of Sent.
    public var hasMailRecipients: Bool { has("mail-recipients") }
    public var hasContactsList: Bool { has("contacts-list") }
}

extension SuiteAPI {
    /// mail-recipients: the suite's suggestions for what the person typed in To, Cc or Bcc (`q`, never anything else).
    public func mailRecipients(q: String, limit: Int = 20) async throws -> MailRecipientList {
        try await client.get("/api/v1/mail/recipients", query: [URLQueryItem(name: "q", value: q), URLQueryItem(name: "limit", value: String(limit))])
    }
}

/// The text of a To, Cc or Bcc field: addresses separated by commas (or semicolons), the last one being typed.
public enum RecipientField {
    static let separators: Set<Character> = [",", ";", "\n"]

    /// What is being typed: the text after the last separator, spaces in front left out.
    public static func currentToken(_ text: String) -> String {
        let tail = text.lastIndex(where: { separators.contains($0) }).map { text[text.index(after: $0)...] } ?? text[...]
        return String(tail.drop(while: { $0.isWhitespace }))
    }

    /// The field with the token being typed replaced by `address`, then ", " for the next one.
    public static func accept(_ address: String, in text: String) -> String {
        let head = text.lastIndex(where: { separators.contains($0) }).map { String(text[...$0]) } ?? ""
        return (head.isEmpty ? "" : head + " ") + address + ", "
    }

    /// The addresses already complete in the field (the one being typed left out), lower case.
    public static func entered(_ text: String) -> [String] {
        guard let last = text.lastIndex(where: { separators.contains($0) }) else { return [] }
        return AddressList.parse(String(text[..<last])).addresses.map { $0.lowercased() }
    }
}
