import Foundation

// The invite box (`invites`, `invite-send`, `invite-revoke`; the suite's docs/invites.md): how many invites the
// account has left, whether one may go out now, and the invites it sent.

/// `GET /api/v1/invites`.
public struct InviteStatus: Codable, Sendable, Hashable {
    /// Whether an invite can go out now.
    @LooseBool public var open: Bool
    public var left: Int
    public var quota: Int?
    public var used: Int?
    /// How long to wait when it is a matter of time (a new account, or after a limit was lifted).
    public var opensInDays: Int?
    /// Why not, in the suite's sentence ("Invites open in 12 days.").
    public var reason: String?
    public var items: [InviteItem]?
    public var total: Int?
    // hearthd 0.117.0 (identity 018, the rolling window); absent from older suites.
    /// An administrator made the account unlimited: `left` then reads 999, which the box never shows.
    public var unlimited: Bool?
    /// At most `limit` invites in any `windowDays` days (null when unlimited).
    public var limit: Int?
    public var windowDays: Int?
    /// When none is left: the days until the oldest leaves the window, and when.
    public var nextFreeInDays: Int?
    public var nextFreeAt: String?

    public init(open: Bool, left: Int, quota: Int? = nil, used: Int? = nil, opensInDays: Int? = nil, reason: String? = nil, items: [InviteItem]? = nil,
                unlimited: Bool? = nil, limit: Int? = nil, windowDays: Int? = nil, nextFreeInDays: Int? = nil, nextFreeAt: String? = nil) {
        self._open = LooseBool(wrappedValue: open); self.left = left; self.quota = quota; self.used = used
        self.opensInDays = opensInDays; self.reason = reason; self.items = items; self.total = items?.count
        self.unlimited = unlimited; self.limit = limit; self.windowDays = windowDays; self.nextFreeInDays = nextFreeInDays; self.nextFreeAt = nextFreeAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _open = try c.decode(LooseBool.self, forKey: .open)
        left = (try? c.decode(Int.self, forKey: .left)) ?? 0
        quota = try? c.decode(Int.self, forKey: .quota)
        used = try? c.decode(Int.self, forKey: .used)
        opensInDays = try? c.decode(Int.self, forKey: .opensInDays)
        reason = try? c.decode(String.self, forKey: .reason)
        items = try? c.decode([InviteItem].self, forKey: .items)
        total = try? c.decode(Int.self, forKey: .total)
        unlimited = (try? c.decodeIfPresent(LooseBool.self, forKey: .unlimited))?.wrappedValue
        limit = try? c.decode(Int.self, forKey: .limit)
        windowDays = try? c.decode(Int.self, forKey: .windowDays)
        nextFreeInDays = try? c.decode(Int.self, forKey: .nextFreeInDays)
        nextFreeAt = try? c.decode(String.self, forKey: .nextFreeAt)
    }

    enum CodingKeys: String, CodingKey {
        case open, left, quota, used, opensInDays, reason, items, total, unlimited, limit, windowDays, nextFreeInDays, nextFreeAt
    }

    /// Unlimited by an administrator (the field), never read from 999 alone.
    public var isUnlimited: Bool { unlimited ?? false }
}

public struct InviteItem: Codable, Sendable, Hashable, Identifiable {
    public var inviteId: Int64
    public var address: String
    /// sent, accepted, expired or revoked.
    public var status: String
    public var createdAt: String?
    public var expiresAt: String?
    public var acceptedAt: String?
    public var account: String?
    public var id: Int64 { inviteId }
    public init(inviteId: Int64, address: String, status: String) { self.inviteId = inviteId; self.address = address; self.status = status }
}

public struct InviteSendRequest: Codable, Sendable { public var address: String }

/// `POST /api/v1/invites` (201). `mailError` and `link` when the mail could not go out (the invite is made).
public struct InviteSendResult: Codable, Sendable, Hashable {
    public var inviteId: Int64?
    public var address: String?
    @LooseBool public var mailed: Bool
    public var left: Int
    public var expiresAt: String?
    public var mailError: String?
    public var link: String?
    public init(inviteId: Int64? = nil, address: String? = nil, mailed: Bool = true, left: Int, mailError: String? = nil, link: String? = nil) {
        self.inviteId = inviteId; self.address = address; self._mailed = LooseBool(wrappedValue: mailed); self.left = left
        self.mailError = mailError; self.link = link
    }
}

/// The box's words and state, as the suite's own header says them (`share/theme/default/header.html.ep`): one place
/// so the iPhone, the iPad and the tests agree.
public enum InviteBox {
    /// The field's placeholder: "You have 5 invites left" while open; else why not, short: "Invites open in 12 days",
    /// "No invites left", "Invites are paused".
    /// "Invites: unlimited" for an account an administrator made unlimited (never its 999); "Next invite in 3 days"
    /// when the window's invites are all out and the suite says when the oldest leaves it (hearthd 0.117.0).
    public static func words(_ s: InviteStatus) -> String {
        if s.open && s.isUnlimited { return "Invites: unlimited" }
        if s.open { return s.left == 1 ? "You have 1 invite left" : "You have \(s.left) invites left" }
        if let d = s.opensInDays { return d == 1 ? "Invites open in 1 day" : "Invites open in \(d) days" }
        if s.left <= 0, let d = s.nextFreeInDays { return d == 1 ? "Next invite in 1 day" : "Next invite in \(max(d, 0)) days" }
        if s.left <= 0 { return "No invites left" }
        return "Invites are paused"
    }

    /// The whole sentence behind the short words (the suite's `reason`), shown under a frozen box.
    public static func sentence(_ s: InviteStatus) -> String? {
        guard !s.open else { return nil }
        let r = s.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return r.isEmpty ? nil : r
    }

    /// The collapsed control's number: the invites left while open, nothing while frozen.
    public static func badge(_ s: InviteStatus) -> String? { s.open ? (s.isUnlimited ? "∞" : String(s.left)) : nil }

    /// An address worth sending: something@something.tld, no spaces. The suite checks the rest and answers in words.
    public static func looksLikeAddress(_ a: String) -> Bool {
        let t = a.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isWhitespace) else { return false }
        let parts = t.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let host = parts[1]
        return host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
    }

    /// The Invite button: only while open and with an address typed.
    public static func canSend(_ s: InviteStatus?, address: String) -> Bool {
        guard let s, s.open else { return false }
        return looksLikeAddress(address)
    }

    /// The status after a send went through, before the suite is asked again: the count the answer gave.
    public static func after(_ s: InviteStatus, sent r: InviteSendResult) -> InviteStatus {
        var n = s
        if s.isUnlimited { n.used = (s.used ?? 0) + 1; return n }
        n.left = max(r.left, 0)
        n.used = (s.used ?? 0) + 1
        if n.left == 0 { n.open = false; n.reason = "You have no invites left." }
        return n
    }

    /// What the box says once an invite went out.
    public static func sentWords(_ r: InviteSendResult, to address: String) -> String {
        let who = r.address ?? address
        if let e = r.mailError, !e.isEmpty {
            return "The invite to \(who) is made, but the mail did not go out (\(e)). Hand them the link yourself."
        }
        return "Invite sent to \(who)."
    }
}
