import Foundation
import HearthAPI

/// The unread counts over the attached accounts: the app icon's badge is the total, the red number beside the
/// account menu is the accounts not on screen.
public struct UnreadTotals: Sendable, Equatable {
    public let total: Int
    /// The accounts other than the active one (0: the red number is hidden).
    public let others: Int

    public init(unread: [String: Int], active: String?) {
        total = unread.values.reduce(0) { $0 + max($1, 0) }
        others = unread.filter { $0.key != active }.values.reduce(0) { $0 + max($1, 0) }
    }
}

/// One new message for a notification, with the account it came to.
public struct AccountMail: Sendable, Equatable {
    public let account: String
    public let change: MailChange
    public init(account: String, change: MailChange) { self.account = account; self.change = change }
}

/// The poll over every attached account (the refresh, the background check): each account's `mail-changes` from its
/// own cursor; one account that cannot be reached does not stop the others.
public enum MultiPoll {
    /// `check` polls one account and returns its new messages; the new messages of all, in the order of `accounts`.
    public static func run(_ accounts: [String], isolation: isolated (any Actor)? = #isolation,
                           check: (String) async throws -> [MailChange]) async -> (new: [AccountMail], failed: [String]) {
        var new: [AccountMail] = []
        var failed: [String] = []
        for a in accounts {
            do { new += try await check(a).map { AccountMail(account: a, change: $0) } }
            catch { failed.append(a) }
        }
        return (new, failed)
    }
}

extension MailPoll {
    /// INBOX's unread count in a `mail-changes` answer (nil when it does not say).
    public static func inboxUnseen(_ changes: MailChanges, mailbox: String = "INBOX") -> Int64? {
        changes.mailboxes.first { $0.name == mailbox }?.unseen
    }
}

/// What a new-mail notification carries, so a tap opens the message in the right account.
public struct MailNotificationRoute: Sendable, Hashable {
    public let account: String
    public let mailbox: String
    public let uid: Int64
    public init(account: String, mailbox: String, uid: Int64) { self.account = account; self.mailbox = mailbox; self.uid = uid }

    public var userInfo: [String: String] { ["account": account, "mailbox": mailbox, "uid": String(uid)] }
    /// The notification's identifier: one per message per account.
    public var identifier: String { "mail-\(account)-\(uid)" }

    public init?(userInfo: [AnyHashable: Any]) {
        guard let a = userInfo["account"] as? String, !a.isEmpty else { return nil }
        let uid: Int64?
        switch userInfo["uid"] {
        case let s as String: uid = Int64(s)
        case let n as Int64: uid = n
        case let n as Int: uid = Int64(n)
        case let n as NSNumber: uid = n.int64Value
        default: uid = nil
        }
        guard let uid else { return nil }
        self.init(account: a, mailbox: userInfo["mailbox"] as? String ?? "INBOX", uid: uid)
    }
}
