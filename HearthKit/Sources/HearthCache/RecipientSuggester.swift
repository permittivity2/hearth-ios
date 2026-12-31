import Foundation
import HearthAPI

/// Where a suggested address comes from (the small icon beside it). Listed best first: an address known in several
/// places shows the first one it has.
public enum RecipientSource: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    /// The suite's address book (mail-recipients' `contact`, contacts-list, or the app's copy of the address book).
    case contact
    /// Someone the account wrote to (mail-recipients' `recent`, or the app's own copy of Sent).
    case recent
    /// A contact imported into the app ("On this phone only").
    case phone
    /// The phone's own contacts, read live when Settings allows it (on this phone only).
    case phoneLive

    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
    /// A source that never leaves the device.
    public var isPhone: Bool { self == .phone || self == .phoneLive }
}

/// One address a source offers, before merging.
public struct RecipientCandidate: Sendable, Hashable {
    public var name: String?
    public var address: String
    public var source: RecipientSource
    public var starred: Bool
    /// How many times the account wrote to it (0: never, or not known).
    public var uses: Int
    public var lastUsed: Date?
    public var label: String?

    public init(name: String? = nil, address: String, source: RecipientSource, starred: Bool = false, uses: Int = 0,
                lastUsed: Date? = nil, label: String? = nil) {
        self.name = name; self.address = address; self.source = source; self.starred = starred
        self.uses = uses; self.lastUsed = lastUsed; self.label = label
    }
}

/// What the list under the field shows: one row per address.
public struct RecipientSuggestion: Sendable, Hashable, Identifiable {
    public var name: String?
    public var address: String
    /// The best source it came from (the row's icon).
    public var source: RecipientSource
    public var sources: Set<RecipientSource>
    public var starred: Bool
    public var uses: Int
    public var lastUsed: Date?
    public var label: String?
    /// How well it matched: 0 the address or the whole name starts with the text, 1 a word of the name or a part of
    /// the address does, 2 the text (two letters or more) is somewhere in it.
    public var match: Int
    public var id: String { address.lowercased() }
    /// Known only from the phone (imported or live).
    public var phoneOnly: Bool { sources.allSatisfy(\.isPhone) }
    /// The name when there is one, else the address.
    public var title: String { (name?.isEmpty == false ? name : nil) ?? address }
}

/// Merges the sources' candidates into one ranked list for the text being typed. Everything happens on the device;
/// nothing here sends or logs anything.
///
/// The order is deterministic: the match (the address or the name starting with the text first), then starred, then
/// frequency x recency, then the phone-only ones, then the name and the address. The account's own addresses (its
/// address, its masked addresses at `<local>.<domain>`, its aliases) are never offered, nor one already in the fields.
public struct RecipientSuggester: Sendable {
    public var identities: MailIdentities?
    public var account: String?
    public var now: Date
    public var limit: Int

    public init(identities: MailIdentities?, account: String?, now: Date = Date(), limit: Int = 8) {
        self.identities = identities; self.account = account; self.now = now; self.limit = limit
    }

    /// The text folded the way the matching reads it: case and accents aside, spaces trimmed.
    public static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// How well `q` (folded) matches a name and an address, or nil.
    public static func match(_ q: String, name: String?, address: String) -> Int? {
        guard !q.isEmpty else { return nil }
        let a = fold(address), n = fold(name ?? "")
        if a.hasPrefix(q) || (!n.isEmpty && n.hasPrefix(q)) { return 0 }
        let local = a.split(separator: "@").first.map(String.init) ?? a
        let addressParts = local.split(whereSeparator: { ".-_+".contains($0) }).map(String.init)
            + (a.split(separator: "@").dropFirst().first.map { [String($0)] } ?? [])
        let words = n.split(whereSeparator: { $0.isWhitespace || ",.-'\"()".contains($0) }).map(String.init)
        if (words + addressParts).contains(where: { $0.hasPrefix(q) }) { return 1 }
        // somewhere inside: from two letters on (one letter is in nearly every address)
        if q.count >= 2, a.contains(q) || n.contains(q) { return 2 }
        return nil
    }

    /// Frequency x recency: the uses, worth less the longer ago the last one was (half after 30 days).
    public func score(uses: Int, lastUsed: Date?) -> Double {
        let n = Double(max(uses, lastUsed == nil ? 0 : 1))
        guard n > 0 else { return 0 }
        let days = max(0, now.timeIntervalSince(lastUsed ?? .distantPast) / 86400)
        return n / (1 + days / 30)
    }

    /// Whether the address is the account's own (its address, a masked address at its own domain, an alias).
    public func isOwn(_ address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces).lowercased()
        if let account, account.lowercased() == a { return true }
        if let ids = identities ?? MailIdentities.fallback(email: account), ReplyFrom.matches(a, ids) { return true }
        return false
    }

    /// The ranked suggestions for what is typed (`query`, the token after the last comma), less `excluding`.
    public func suggest(_ query: String, from candidates: [RecipientCandidate], excluding: [String] = []) -> [RecipientSuggestion] {
        let q = Self.fold(query)
        guard !q.isEmpty else { return [] }
        let skip = Set(excluding.map { $0.lowercased() })
        var merged: [String: RecipientSuggestion] = [:]
        var order: [String] = []
        for c in candidates {
            let address = c.address.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = address.lowercased()
            guard ReplyFrom.looksLikeAddress(address), !skip.contains(key), !isOwn(address) else { continue }
            let name = c.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName = (name?.isEmpty == false && name?.lowercased() != key) ? name : nil
            if var s = merged[key] {
                // the best source's name wins; a name fills a row that had none
                if c.source < s.source { s.source = c.source; if let cleanName { s.name = cleanName } }
                else if s.name == nil { s.name = cleanName }
                s.sources.insert(c.source)
                s.starred = s.starred || c.starred
                s.uses = max(s.uses, c.uses)
                if let l = c.lastUsed, l > (s.lastUsed ?? .distantPast) { s.lastUsed = l }
                if s.label == nil { s.label = c.label }
                merged[key] = s
            } else {
                merged[key] = RecipientSuggestion(name: cleanName, address: address, source: c.source, sources: [c.source], starred: c.starred,
                                                  uses: c.uses, lastUsed: c.lastUsed, label: c.label, match: 3)
                order.append(key)
            }
        }
        var out: [RecipientSuggestion] = []
        for key in order {
            guard var s = merged[key], let m = Self.match(q, name: s.name, address: s.address) else { continue }
            s.match = m
            out.append(s)
        }
        out.sort { a, b in
            if a.match != b.match { return a.match < b.match }
            if a.starred != b.starred { return a.starred }
            let sa = score(uses: a.uses, lastUsed: a.lastUsed), sb = score(uses: b.uses, lastUsed: b.lastUsed)
            if sa != sb { return sa > sb }
            if a.phoneOnly != b.phoneOnly { return !a.phoneOnly }
            let ta = Self.fold(a.title), tb = Self.fold(b.title)
            if ta != tb { return ta < tb }
            return a.id < b.id
        }
        return Array(out.prefix(limit))
    }
}

// MARK: the sources, as candidates

extension RecipientSuggester {
    /// The suite's answer to mail-recipients.
    public static func candidates(_ list: MailRecipientList) -> [RecipientCandidate] {
        list.items.map { r in
            RecipientCandidate(name: r.name, address: r.address, source: r.source == "recent" ? .recent : .contact, starred: r.starred,
                               uses: r.uses ?? (r.source == "recent" ? 1 : 0), lastUsed: parseDate(r.lastUsed), label: r.label)
        }
    }

    /// Cards of the suite's address book (contacts-list, or the app's copy of it): one candidate per address.
    public static func candidates(_ contacts: [Contact]) -> [RecipientCandidate] {
        contacts.flatMap { c in
            c.allEmails.map { RecipientCandidate(name: c.name ?? c.org, address: $0.value, source: .contact, starred: c.starred, label: $0.label ?? $0.type) }
        }
    }

    /// Contacts of the phone (imported into the app, or read live): never sent anywhere.
    public static func candidates(_ local: [LocalContact], live: Bool) -> [RecipientCandidate] {
        local.flatMap { c in
            c.emails.map { RecipientCandidate(name: c.name.isEmpty ? c.org : c.name, address: $0, source: live ? .phoneLive : .phone) }
        }
    }

    /// The people the account wrote to, from the app's copy of Sent: one per address, counted, with the last date.
    public static func recents(fromSent headers: [MailHeader]) -> [RecipientCandidate] {
        var byKey: [String: RecipientCandidate] = [:]
        var order: [String] = []
        for h in headers {
            let when = parseDate(h.date)
            for m in ReplyFrom.mailboxes(in: h.to) + ReplyFrom.mailboxes(in: h.cc) + ReplyFrom.mailboxes(in: h.bcc) {
                let key = m.address.lowercased()
                if var c = byKey[key] {
                    c.uses += 1
                    if let when, when > (c.lastUsed ?? .distantPast) { c.lastUsed = when; if let n = m.name { c.name = n } }
                    if c.name == nil { c.name = m.name }
                    byKey[key] = c
                } else {
                    byKey[key] = RecipientCandidate(name: m.name, address: m.address, source: .recent, uses: 1, lastUsed: when)
                    order.append(key)
                }
            }
        }
        return order.compactMap { byKey[$0] }
    }

    /// The suite's stamps (ISO 8601) and a mail's Date line.
    public static func parseDate(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for f in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "yyyy-MM-dd HH:mm:ssXXXXX"] {
            df.dateFormat = f
            if let d = df.date(from: s) { return d }
        }
        return nil
    }
}

/// The suite's answers for the session, per account and typed text, so the same letters are not asked twice. Held in
/// memory only: never written to the device's copy.
public final class RecipientAnswerCache: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: [RecipientCandidate]] = [:]
    public init() {}
    public static let shared = RecipientAnswerCache()

    public func get(_ account: String, _ q: String) -> [RecipientCandidate]? {
        lock.withLock { answers[account + "\u{1}" + RecipientSuggester.fold(q)] }
    }
    public func put(_ account: String, _ q: String, _ c: [RecipientCandidate]) {
        lock.withLock {
            if answers.count > 500 { answers.removeAll() }
            answers[account + "\u{1}" + RecipientSuggester.fold(q)] = c
        }
    }
    public func clear() { lock.withLock { answers.removeAll() } }
}
