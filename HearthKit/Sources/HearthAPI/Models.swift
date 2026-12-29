import Foundation

// The API's answers as the records in the suite's ability index describe them (`GET /api/v1`). Decoded with
// snake_case keys converted; every field a suite may leave out is optional. Timestamps stay strings (ISO 8601 UTC,
// the notes app writes "2026-12-20 10:00:00+00") and are formatted by the UI.

/// A JSON boolean that also takes the 0/1 and "0"/"1" older suites answered; missing is false.
@propertyWrapper
public struct LooseBool: Codable, Sendable, Hashable {
    public var wrappedValue: Bool
    public init(wrappedValue: Bool) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { wrappedValue = false }
        else if let b = try? c.decode(Bool.self) { wrappedValue = b }
        else if let i = try? c.decode(Int.self) { wrappedValue = i != 0 }
        else if let s = try? c.decode(String.self) { wrappedValue = ["1", "true", "yes"].contains(s.lowercased()) }
        else { wrappedValue = false }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    public func decode(_ type: LooseBool.Type, forKey key: Key) throws -> LooseBool {
        try decodeIfPresent(type, forKey: key) ?? LooseBool(wrappedValue: false)
    }
}

// MARK: account

public struct Account: Codable, Sendable, Hashable {
    public var accountId: Int64?
    public var email: String
    public var displayName: String?
    public var roles: [String]?
    public var status: String?
    public var domain: String?
    public var app: AccountApp?
    public var token: TokenInfo?
    public init(email: String, displayName: String? = nil) { self.email = email; self.displayName = displayName }
}

public struct AccountApp: Codable, Sendable, Hashable {
    public var connectUrl: String?
    public var githubUrl: String?
}

public struct TokenInfo: Codable, Sendable, Hashable {
    public var kind: String?
    public var scope: String?
    public var expiresAt: String?
}

// MARK: mail

public struct Mailbox: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var role: String?
    public var messages: Int64?
    public var unseen: Int64?
    public var id: String { name }
    public init(name: String, role: String? = nil, messages: Int64? = nil, unseen: Int64? = nil) {
        self.name = name; self.role = role; self.messages = messages; self.unseen = unseen
    }
}

public struct MailboxList: Codable, Sendable, Hashable {
    public var items: [Mailbox]
}

public struct MailFlags: Codable, Sendable, Hashable {
    @LooseBool public var seen: Bool
    @LooseBool public var flagged: Bool
    @LooseBool public var answered: Bool
    @LooseBool public var draft: Bool
    public init(seen: Bool = false, flagged: Bool = false, answered: Bool = false, draft: Bool = false) {
        self.seen = seen; self.flagged = flagged; self.answered = answered; self.draft = draft
    }
}

public struct MailHeader: Codable, Sendable, Hashable, Identifiable {
    public var uid: Int64
    public var from: String?
    public var to: String?
    public var cc: String?
    public var bcc: String?
    public var subject: String?
    public var date: String?
    public var flags: MailFlags?
    public var size: Int64?
    @LooseBool public var hasAttachments: Bool
    public var id: Int64 { uid }
    public var isSeen: Bool { flags?.seen ?? false }
    public var isFlagged: Bool { flags?.flagged ?? false }
    public init(uid: Int64, from: String? = nil, to: String? = nil, subject: String? = nil, date: String? = nil, flags: MailFlags? = nil, hasAttachments: Bool = false) {
        self.uid = uid; self.from = from; self.to = to; self.subject = subject; self.date = date; self.flags = flags
        self.hasAttachments = hasAttachments
    }
}

public struct MailPage: Codable, Sendable, Hashable {
    public var mailbox: String?
    public var items: [MailHeader]
    public var total: Int64?
    /// The UID to pass as `before` for the older page; nil at the end.
    public var next: Int64?
    public init(mailbox: String?, items: [MailHeader], total: Int64? = nil, next: Int64? = nil) {
        self.mailbox = mailbox; self.items = items; self.total = total; self.next = next
    }
}

public struct MailAttachment: Codable, Sendable, Hashable, Identifiable {
    public var index: Int
    public var name: String?
    public var type: String?
    public var size: Int64?
    public var id: Int { index }
}

public struct MailMessage: Codable, Sendable, Hashable {
    public var uid: Int64
    public var mailbox: String?
    public var from: String?
    public var fromAddress: String?
    public var to: String?
    public var cc: String?
    public var bcc: String?
    public var replyTo: String?
    /// The envelope's recipient as the server recorded it, when the answer carries it (`delivered_to`,
    /// `original_to`): the reply-from looks there too.
    public var deliveredTo: String?
    public var originalTo: String?
    public var subject: String?
    public var date: String?
    public var messageId: String?
    public var inReplyTo: String?
    public var flags: MailFlags?
    public var text: String?
    public var textFrom: String?
    public var attachments: [MailAttachment]?
}

public struct SendMailRequest: Codable, Sendable, Hashable {
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var text: String
    public var from: String?
    public var inReplyTo: String?
    public init(to: [String], cc: [String] = [], bcc: [String] = [], subject: String, text: String, from: String? = nil, inReplyTo: String? = nil) {
        self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.text = text; self.from = from; self.inReplyTo = inReplyTo
    }
}

public struct SendMailResult: Codable, Sendable, Hashable {
    public var messageId: String?
    public var from: String?
    public var queued: String?
    public var draftUid: Int64?
}

public struct DraftSaveRequest: Codable, Sendable, Hashable {
    public var uid: Int64?
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var text: String
    /// The address it would go out from (kept with the draft; mail-send checks it).
    public var from: String?
    public var inReplyTo: String?
    public init(uid: Int64?, to: [String], cc: [String], bcc: [String], subject: String, text: String, from: String? = nil, inReplyTo: String?) {
        self.uid = uid; self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.text = text; self.from = from; self.inReplyTo = inReplyTo
    }
}

public struct DraftSaveResult: Codable, Sendable, Hashable {
    public var uid: Int64
    public var mailbox: String?
}

public struct MoveMailRequest: Codable, Sendable { public var mailbox: String; public var to: String }
public struct FlagMailRequest: Codable, Sendable {
    public var mailbox: String
    public var seen: Bool?
    public var flagged: Bool?
}

public struct MailChange: Codable, Sendable, Hashable {
    public var uid: Int64
    public var seen: LooseBool?
    public var flags: MailFlags?
    public var date: String?
    public var from: String?
    public var subject: String?
    public var gone: LooseBool?
    public var isSeen: Bool { seen?.wrappedValue ?? flags?.seen ?? false }
    public var isGone: Bool { gone?.wrappedValue ?? false }
    public init(uid: Int64, seen: Bool, from: String?, subject: String?) {
        self.uid = uid; self.seen = LooseBool(wrappedValue: seen); self.from = from; self.subject = subject
    }
}

public struct MailboxChanges: Codable, Sendable, Hashable {
    public var name: String
    public var total: Int64?
    public var unseen: Int64?
    public var uidvalidity: Int64?
    public var uidnext: Int64?
    public var changed: [MailChange]?
}

public struct MailChanges: Codable, Sendable, Hashable {
    public var cursor: String?
    public var mailboxes: [MailboxChanges]
    public init(cursor: String?, mailboxes: [MailboxChanges]) { self.cursor = cursor; self.mailboxes = mailboxes }
}

// MARK: search

public struct SearchHit: Codable, Sendable, Hashable {
    public var kind: String?
    public var title: String?
    public var snippet: String?
    public var when: String?
    public var url: String?
    public var folder: String?
    public var uid: Int64?

    /// The message a mail hit names: the fields, else `_mbox`/`_uid` of its webmail link.
    public var mailTarget: (mailbox: String, uid: Int64)? {
        var box = folder
        var id = uid
        if let url, let comps = URLComponents(string: url) {
            for item in comps.queryItems ?? [] {
                if item.name == "_mbox", box == nil { box = item.value }
                if item.name == "_uid", id == nil, let v = item.value { id = Int64(v) }
            }
        }
        if let box, let id { return (box, id) }
        return nil
    }
}

public struct SearchSource: Codable, Sendable, Hashable {
    public var total: Int64?
    @LooseBool public var more: Bool
    public var hits: [SearchHit]?
    public var error: String?
    public var note: String?
}

public struct SearchAnswer: Codable, Sendable, Hashable {
    public var q: String?
    public var sources: [String]?
    public var results: [String: SearchSource]?
}

// MARK: drive

public struct DriveItem: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var parentId: Int64?
    public var name: String
    /// folder, image, video, pdf, text, or nil.
    public var kind: String?
    public var size: Int64?
    @LooseBool public var isDir: Bool
    public var modified: String?
    public init(id: Int64, parentId: Int64? = nil, name: String, kind: String? = nil, size: Int64? = nil, isDir: Bool = false, modified: String? = nil) {
        self.id = id; self.parentId = parentId; self.name = name; self.kind = kind; self.size = size; self.isDir = isDir; self.modified = modified
    }
}

public struct DriveListing: Codable, Sendable, Hashable {
    public var total: Int64?
    @LooseBool public var truncated: Bool
    public var items: [DriveItem]
    public init(items: [DriveItem]) { self.items = items; self.total = Int64(items.count); self.truncated = false }
}

public struct DriveMkdirRequest: Codable, Sendable { public var id: Int64?; public var name: String }
public struct DriveRenameRequest: Codable, Sendable { public var id: Int64; public var name: String }
public struct DriveShareRequest: Codable, Sendable { public var id: Int64; public var expiresDays: Int }

public struct DriveResult: Codable, Sendable, Hashable {
    @LooseBool public var ok: Bool
    public var id: Int64?
    public var notice: String?
    public var url: String?
    public var token: String?
}

public struct DriveUploadResult: Codable, Sendable, Hashable {
    public var uploaded: Int?
    public var notice: String?
}

public struct UploadStartRequest: Codable, Sendable {
    public var parentId: Int64?
    public var name: String
    public var size: Int64
    public var sha256: String?
    public init(parentId: Int64?, name: String, size: Int64, sha256: String?) {
        self.parentId = parentId; self.name = name; self.size = size; self.sha256 = sha256
    }
}

public struct UploadStartResult: Codable, Sendable, Hashable {
    public var uploadId: String
    public var partSize: Int64?
    public var parts: Int?
}

public struct UploadStatus: Codable, Sendable, Hashable {
    public var received: [Int]?
    public var missing: [Int]?
}

// MARK: notes

public struct Note: Codable, Sendable, Hashable, Identifiable {
    public var noteId: Int64
    public var title: String?
    public var format: String?
    public var notebook: String?
    public var folder: String?
    public var pinned: LooseBool?
    public var revision: Int64?
    public var createdAt: String?
    public var updatedAt: String?
    public var preview: String?
    public var body: String?
    public var id: Int64 { noteId }
    public init(noteId: Int64, title: String?, body: String? = nil, revision: Int64? = nil, updatedAt: String? = nil) {
        self.noteId = noteId; self.title = title; self.body = body; self.revision = revision; self.updatedAt = updatedAt
    }
}

public struct NotesList: Codable, Sendable, Hashable { public var notes: [Note] }

public struct NoteCreateRequest: Codable, Sendable {
    public var title: String
    public var body: String
    public var format: String = "markdown"
    public init(title: String, body: String) { self.title = title; self.body = body }
}

public struct NoteUpdateRequest: Codable, Sendable {
    public var revision: Int64
    public var title: String
    public var body: String
    public init(revision: Int64, title: String, body: String) { self.revision = revision; self.title = title; self.body = body }
}
