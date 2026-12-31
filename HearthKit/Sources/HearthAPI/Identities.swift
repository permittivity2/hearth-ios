import Foundation

// The reply-from identities (`mail-identities`, hearthd 0.117.0; the suite's docs/api.md): the addresses the account
// may write from, and the rule a reply or a forward picks its From by.

/// `GET /api/v1/mail/identities`.
public struct MailIdentities: Codable, Sendable, Hashable {
    /// The account's own address (the From of a new message).
    public var `default`: String?
    /// `*@<local>.<domain>`: every address at the account's own domain may be written from (null when its address is
    /// under no mail domain).
    public var ownDomain: String?
    public var total: Int?
    /// The whole rule in a sentence ("you may send from ann@example.com, any address at ann.example.com, ...").
    public var rule: String?
    public var items: [MailIdentity]

    public init(default: String?, ownDomain: String? = nil, rule: String? = nil, items: [MailIdentity]) {
        self.default = `default`; self.ownDomain = ownDomain; self.rule = rule; self.items = items; self.total = items.count
    }

    /// What the app knows without the list (an older suite, or no copy yet): the account's address and its own
    /// domain `<local>.<domain>`, the rule every Hearth suite has had.
    public static func fallback(email: String?) -> MailIdentities? {
        guard let email = email?.trimmingCharacters(in: .whitespaces), let at = email.lastIndex(of: "@") else { return nil }
        let local = email[..<at], domain = email[email.index(after: at)...]
        guard !local.isEmpty, !domain.isEmpty else { return nil }
        let pattern = "*@\(local).\(domain)".lowercased()
        return MailIdentities(default: email, ownDomain: pattern, items: [
            MailIdentity(address: email, kind: "own", isDefault: true, identity: email),
            MailIdentity(address: pattern, kind: "own-domain-pattern", identity: nil)])
    }
}

public struct MailIdentity: Codable, Sendable, Hashable, Identifiable {
    public var address: String
    /// own, own-domain-pattern, alias, catch-all-domain.
    public var kind: String
    public var name: String?
    public var isDefault: Bool?
    public var note: String?
    /// The one address to offer for the item (null for a pattern: any address there may be typed).
    public var identity: String?
    public var id: String { address.lowercased() }

    enum CodingKeys: String, CodingKey { case address, kind, name, isDefault = "default", note, identity }

    public init(address: String, kind: String, name: String? = nil, isDefault: Bool = false, note: String? = nil, identity: String?) {
        self.address = address; self.kind = kind; self.name = name; self.isDefault = isDefault; self.note = note; self.identity = identity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        address = try c.decode(String.self, forKey: .address)
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "alias"
        name = try? c.decode(String.self, forKey: .name)
        isDefault = (try? c.decode(LooseBool.self, forKey: .isDefault))?.wrappedValue
        note = try? c.decode(String.self, forKey: .note)
        identity = try? c.decode(String.self, forKey: .identity)
    }

    /// A pattern (`*@domain`): any address at the domain may be written from.
    public var isPattern: Bool { address.hasPrefix("*@") }
    /// The domain a pattern stands for.
    public var patternDomain: String? { isPattern ? String(address.dropFirst(2)).lowercased() : nil }
}

/// An address with the name written beside it, when there was one.
public struct NamedAddress: Sendable, Hashable {
    public var name: String?
    public var address: String
    public init(name: String?, address: String) { self.name = name; self.address = address }
}

/// Which address a reply, a reply-all or a forward goes out from, and whether a typed one is the account's.
public enum ReplyFrom {
    /// The bare addresses of an address header, in order: `ann@x.org`, `Ann <ann@x.org>`, `"Doe, Ann" <ann@x.org>`,
    /// `<ann@x.org>`, several separated by commas (a comma inside quotes or angle brackets is not a separator).
    public static func addresses(in header: String?) -> [String] { parts(of: header).compactMap(bare) }

    /// The mailboxes of an address header with their display names (`"Doe, Ann" <ann@x.org>` -> Doe, Ann +
    /// ann@x.org; a bare address has no name).
    public static func mailboxes(in header: String?) -> [NamedAddress] {
        parts(of: header).compactMap { p in
            guard let a = bare(p) else { return nil }
            var name: String?
            if let lt = p.lastIndex(of: "<") {
                let n = p[..<lt].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                if !n.isEmpty, n.lowercased() != a.lowercased() { name = n }
            }
            return NamedAddress(name: name, address: a)
        }
    }

    /// One header split at its separators (a comma or semicolon outside quotes, angle brackets and comments).
    static func parts(of header: String?) -> [String] {
        guard let header, !header.isEmpty else { return [] }
        var parts: [String] = [], cur = "", quoted = false, angle = 0, comment = 0
        var prev: Character = " "
        for ch in header {
            if ch == "\"" && prev != "\\" && angle == 0 && comment == 0 { quoted.toggle() }
            else if !quoted {
                if ch == "<" { angle += 1 } else if ch == ">" { angle = max(0, angle - 1) }
                else if ch == "(" { comment += 1 } else if ch == ")" { comment = max(0, comment - 1) }
            }
            if (ch == "," || ch == ";") && !quoted && angle == 0 && comment == 0 { parts.append(cur); cur = "" } else { cur.append(ch) }
            prev = ch
        }
        parts.append(cur)
        return parts
    }

    /// One mailbox's bare address, or nil when it holds none.
    static func bare(_ s: String) -> String? {
        var t = s
        if let lt = t.lastIndex(of: "<"), let gt = t[lt...].firstIndex(of: ">") {
            t = String(t[t.index(after: lt)..<gt])
        } else {
            // no angle brackets: drop a (comment), keep the word with an @
            t = t.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
            t = t.split(whereSeparator: \.isWhitespace).first { $0.contains("@") }.map(String.init) ?? ""
        }
        t = t.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        if t.lowercased().hasPrefix("mailto:") { t.removeFirst(7) }
        guard let at = t.lastIndex(of: "@"), at != t.startIndex, t.index(after: at) != t.endIndex, !t.contains(where: \.isWhitespace) else { return nil }
        return t
    }

    static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let d = address[address.index(after: at)...]
        return d.isEmpty ? nil : d.lowercased()
    }

    /// Whether the account may write from `address` as the list says: an item's address or identity (case does not
    /// matter), or any address at a pattern's domain (its own domain -- the masked addresses -- or a catch-all's).
    public static func matches(_ address: String, _ ids: MailIdentities) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces).lowercased()
        guard let d = domain(of: a) else { return false }
        if ids.default?.lowercased() == a { return true }
        if let own = ids.ownDomain?.lowercased(), own.hasPrefix("*@"), own.dropFirst(2) == d { return true }
        for i in ids.items {
            if let pd = i.patternDomain { if pd == d { return true } }
            else if i.address.lowercased() == a { return true }
            if i.identity?.lowercased() == a { return true }
        }
        return false
    }

    /// The From of a reply, a reply-all or a forward: the first address the original went to that is the account's --
    /// X-Original-To (the envelope's, where the server keeps it), then To, Cc, then Delivered-To -- as it was written
    /// there; else the account's own address.
    public static func pick(originalTo: String? = nil, to: String?, cc: String?, deliveredTo: String? = nil,
                            identities ids: MailIdentities?, fallback: String?) -> String? {
        let own = ids?.default ?? fallback
        guard let ids else { return own }
        for h in [originalTo, to, cc, deliveredTo] {
            for a in addresses(in: h) where matches(a, ids) { return a }
        }
        return own
    }

    /// Reply all's recipients: the sender first, then everyone else in the original's To and in its Cc, each once
    /// (case does not matter), less the account's own addresses.
    public static func replyAll(sender: String, to: String?, cc: String?, identities ids: MailIdentities?) -> (to: [String], cc: [String]) {
        var seen = Set<String>()
        func keep(_ a: String) -> Bool {
            if let ids, matches(a, ids) { return false }
            return seen.insert(a.lowercased()).inserted
        }
        let s = sender.trimmingCharacters(in: .whitespaces)
        var t = s.isEmpty ? [] : [s]
        if !s.isEmpty { seen.insert(s.lowercased()) }
        t += addresses(in: to).filter(keep)
        return (t, addresses(in: cc).filter(keep))
    }

    /// The menu's rows for a search: every item whose address, identity, name or note holds the text (case does not
    /// matter), in the list's order; all of them for an empty search.
    public static func filter(_ items: [MailIdentity], _ text: String) -> [MailIdentity] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { i in
            i.address.lowercased().contains(q) || (i.identity?.lowercased().contains(q) ?? false)
                || (i.note?.lowercased().contains(q) ?? false)
        }
    }

    /// An address worth trying: one @, something before it, a dotted domain after it, no spaces.
    public static func looksLikeAddress(_ s: String) -> Bool { InviteBox.looksLikeAddress(s) }
}
