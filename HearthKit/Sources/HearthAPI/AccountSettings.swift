import Foundation

// Settings screens over the API (hearthd 0.120.0; the suite's docs/api.md): the blocked addresses, the identities as
// the webmail keeps them, and the AI approvals.

// MARK: blocked addresses (`blocked-list`, `block-address`, `unblock-address`)

public struct BlockedAddress: Codable, Sendable, Hashable, Identifiable {
    public var address: String
    public var kind: String?
    @LooseBool public var blocked: Bool
    public var blockedAt: String?
    public var blockedVia: String?
    /// The block in words ("blocked 2026-12-10 09:30 from a message's link").
    public var why: String?
    public var id: String { address.lowercased() }
    public init(address: String, why: String? = nil) { self.address = address; self.why = why; self.blocked = true }
}

public struct BlockedList: Codable, Sendable, Hashable {
    public var items: [BlockedAddress]
    public var total: Int?
}

public struct BlockResult: Codable, Sendable, Hashable {
    public var address: String?
    @LooseBool public var blocked: Bool
    /// added, paused or already.
    public var how: String?
}

// MARK: identities (`mail-identity-list`, `mail-identity`, `mail-identity-create|update|delete`)

/// One From line as the webmail keeps it.
public struct IdentityRow: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var email: String
    public var name: String?
    public var organization: String?
    public var replyTo: String?
    public var bcc: String?
    public var signature: String?
    @LooseBool public var htmlSignature: Bool
    @LooseBool public var isDefault: Bool
    /// hearth (filled in by the suite) or you.
    public var madeBy: String?
    public var changed: String?

    enum CodingKeys: String, CodingKey {
        // camelCase: the decoder turns the suite's snake_case keys into these first (and the encoder back)
        case id, email, name, organization, replyTo, bcc, signature, htmlSignature, isDefault = "default", madeBy, changed
    }

    public init(id: Int64, email: String, name: String? = nil, isDefault: Bool = false) {
        self.id = id; self.email = email; self.name = name; self.isDefault = isDefault; self.htmlSignature = false
    }

    /// Whether a search finds it: by address or name, as the suite's `q`.
    public func matches(_ q: String) -> Bool {
        let t = q.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty { return true }
        return email.lowercased().contains(t) || (name?.lowercased().contains(t) ?? false)
    }
}

public struct IdentityPage: Codable, Sendable, Hashable {
    public var items: [IdentityRow]
    public var total: Int?
    public var offset: Int?
    public var limit: Int?
    /// The offset of the next page; nil at the end.
    public var next: Int?
    public var `default`: String?
}

/// The fields of a new identity, or what changes (nil: not sent, kept). An empty string clears a field.
public struct IdentityInput: Codable, Sendable, Hashable {
    public var email: String?
    public var name: String?
    public var organization: String?
    public var replyTo: String?
    public var bcc: String?
    public var signature: String?
    public var isDefault: Bool?
    enum CodingKeys: String, CodingKey { case email, name, organization, replyTo, bcc, signature, isDefault = "default" }
    public init(email: String? = nil, name: String? = nil, organization: String? = nil, replyTo: String? = nil,
                bcc: String? = nil, signature: String? = nil, isDefault: Bool? = nil) {
        self.email = email; self.name = name; self.organization = organization; self.replyTo = replyTo
        self.bcc = bcc; self.signature = signature; self.isDefault = isDefault
    }

    /// Only what differs from `row` (a change); everything given for a new one.
    public static func changes(from row: IdentityRow?, email: String, name: String, organization: String, replyTo: String,
                               bcc: String, signature: String, isDefault: Bool) -> IdentityInput {
        func t(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let row else {
            return IdentityInput(email: t(email), name: t(name), organization: t(organization), replyTo: t(replyTo), bcc: t(bcc),
                                 signature: signature, isDefault: isDefault ? true : nil)
        }
        var i = IdentityInput()
        if t(email).lowercased() != row.email.lowercased() { i.email = t(email) }
        if t(name) != (row.name ?? "") { i.name = t(name) }
        if t(organization) != (row.organization ?? "") { i.organization = t(organization) }
        if t(replyTo) != (row.replyTo ?? "") { i.replyTo = t(replyTo) }
        if t(bcc) != (row.bcc ?? "") { i.bcc = t(bcc) }
        if signature != (row.signature ?? "") { i.signature = signature }
        if isDefault && !row.isDefault { i.isDefault = true }
        return i
    }
}

// MARK: AI approvals (`ai-consents`, `ai-consent-agree`, `ai-consent-withdraw`)

public struct AIConsent: Codable, Sendable, Hashable, Identifiable {
    /// search, calendar, calendar-auto, contacts.
    public var use: String
    public var name: String?
    public var what: String?
    public var `where`: String?
    /// The full words agreed to.
    public var notice: String?
    /// The notice's sha256: what an agreement sends back.
    public var sha: String?
    @LooseBool public var agreed: Bool
    @LooseBool public var stale: Bool
    public var agreedAt: String?
    @LooseBool public var available: Bool
    public var id: String { use }

    public init(use: String, name: String? = nil, notice: String? = nil, sha: String? = nil, agreed: Bool = false, stale: Bool = false, available: Bool = true) {
        self.use = use; self.name = name; self.notice = notice; self.sha = sha
        self.agreed = agreed; self.stale = stale; self.available = available
    }

    /// Whether the use may be asked of the AI now: agreed to the words as they are, and set up in the suite.
    public var inForce: Bool { agreed && !stale && available }

    /// Why an unavailable use cannot be agreed to, in words.
    public static func unavailableWords(suiteHasAI: Bool) -> String {
        suiteHasAI
            ? String(localized: "Not set up in this suite: its administrator has not turned this use of the AI on.")
            : String(localized: "This suite runs no AI service, so nothing is ever sent to one.")
    }
}

public struct AIConsentList: Codable, Sendable, Hashable {
    public var items: [AIConsent]
    public var total: Int?
    /// Whether the suite has an AI service at all.
    public var ai: LooseBool?
    public var suiteHasAI: Bool { ai?.wrappedValue ?? items.contains(where: \.available) }
    public subscript(use: String) -> AIConsent? { items.first { $0.use == use } }
}

extension AbilityIndex {
    public var hasBlocks: Bool { hasAll("blocked-list", "block-address", "unblock-address") }
    public var hasIdentityRows: Bool { hasAll("mail-identity-list", "mail-identity-update") }
    public var hasAIConsents: Bool { hasAll("ai-consents", "ai-consent-agree", "ai-consent-withdraw") }
}

extension SuiteAPI {
    public func blockedList(q: String? = nil) async throws -> BlockedList {
        try await client.get("/api/v1/blocks", query: q.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "q", value: $0)] } ?? [])
    }

    /// block-address: 201 added, 200 already; 400 the account's own address, 404 not the account's -- in the suite's words.
    public func blockAddress(_ address: String) async throws -> BlockResult {
        struct Body: Encodable { let address: String }
        return try await client.send("POST", "/api/v1/blocks", body: Body(address: address.trimmingCharacters(in: .whitespaces)))
    }

    public func unblockAddress(_ address: String) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/blocks/\(address)")
    }

    public func identityList(q: String? = nil, limit: Int = 100, offset: Int = 0) async throws -> IdentityPage {
        var query = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        if let q, !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        return try await client.get("/api/v1/mail/identities/list", query: query)
    }

    public func identity(id: Int64) async throws -> IdentityRow { try await client.get("/api/v1/mail/identities/\(id)") }

    public func identityCreate(_ input: IdentityInput) async throws -> IdentityRow {
        try await client.send("POST", "/api/v1/mail/identities", body: input)
    }

    public func identityUpdate(id: Int64, _ input: IdentityInput) async throws -> IdentityRow {
        try await client.send("PATCH", "/api/v1/mail/identities/\(id)", body: input)
    }

    /// mail-identity-delete: the default answers 409 in the suite's words.
    public func identityDelete(id: Int64) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/mail/identities/\(id)")
    }

    public func aiConsents() async throws -> AIConsentList { try await client.get("/api/v1/ai/consents") }

    /// ai-consent-agree with the sha of the notice shown (a stale copy is refused: 400).
    public func aiConsentAgree(use: String, sha: String) async throws -> AIConsent {
        struct Body: Encodable { let sha: String }
        return try await client.send("POST", "/api/v1/ai/consents/\(use)", body: Body(sha: sha))
    }

    public func aiConsentWithdraw(use: String) async throws -> AIConsent {
        try await client.send("DELETE", "/api/v1/ai/consents/\(use)")
    }
}
