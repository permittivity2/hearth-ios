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
    /// "Your space": mail and drive used and their limits (hearthd 0.122.0).
    public var space: AccountSpace?
    /// The realm's name as a person knows it ("MailMasker"), hearthd 0.148.0; nil from an older realm.
    public var realmName: String?
    /// The optional service "<realm name> Vault" (hearthd 0.148.0): only read here; enrolling is not built yet.
    public var vault: AccountVault?
    public init(email: String, displayName: String? = nil) { self.email = email; self.displayName = displayName }
}

public struct AccountApp: Codable, Sendable, Hashable {
    public var connectUrl: String?
    public var githubUrl: String?
    /// The realm's numbers for the phone's Entry Code (hearthd 0.148.0); an app that does not find them uses 15 and 40320.
    public var entryCode: EntryCodeRules?
}

/// `app.entry_code`: the default and the longest time the app may be away before the Entry Code is asked again.
public struct EntryCodeRules: Codable, Sendable, Hashable {
    public var defaultTimeoutMinutes: Int?
    public var maxTimeoutMinutes: Int?
    public init(defaultTimeoutMinutes: Int? = nil, maxTimeoutMinutes: Int? = nil) {
        self.defaultTimeoutMinutes = defaultTimeoutMinutes; self.maxTimeoutMinutes = maxTimeoutMinutes
    }
    public static let fallbackDefault = 15
    public static let fallbackMax = 40_320
    /// The default in force (the realm's, else 15) and the maximum (the realm's, else 40320); the default never above it.
    public var effectiveMax: Int { Swift.max(1, maxTimeoutMinutes ?? Self.fallbackMax) }
    public var effectiveDefault: Int { Swift.min(Swift.max(1, defaultTimeoutMinutes ?? Self.fallbackDefault), effectiveMax) }
}

/// `vault`: whether the realm's optional Vault is available to this account and whether the account enrolled. Read
/// only; the app shows nothing of it yet.
public struct AccountVault: Codable, Sendable, Hashable {
    @LooseBool public var available: Bool
    public var availableUntil: String?
    @LooseBool public var enrolled: Bool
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
    /// The Content-ID without its angle brackets: what a `cid:` in the HTML names (hearthd 0.122.0).
    public var contentId: String?
    /// A part marked inline, one inside multipart/related with a Content-ID, or one the HTML references by `cid:`
    /// (hearthd 0.122.0; the `cid:` reference since 0.124.0): an image the HTML shows.
    public var inline: LooseBool?
    public var id: Int { index }
    public var isInline: Bool { inline?.wrappedValue ?? false }
    public init(index: Int, name: String? = nil, type: String? = nil, size: Int64? = nil, contentId: String? = nil, inline: Bool = false) {
        self.index = index; self.name = name; self.type = type; self.size = size; self.contentId = contentId; self.inline = LooseBool(wrappedValue: inline)
    }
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
    /// The masked address a reply goes out from by default (the suite's reply identity: the address the message came
    /// to, while it is still the account's and not blocked); nil: the account's own address (hearthd 0.120.0).
    public var replyFrom: String?
    public var subject: String?
    public var date: String?
    public var messageId: String?
    public var inReplyTo: String?
    public var flags: MailFlags?
    public var text: String?
    public var textFrom: String?
    /// The first text/html part as it came (hearthd 0.122.0): shown sandboxed (`HTMLMail`); nil: the text only.
    public var html: String?
    /// The HTML was cut at 1 MiB of characters.
    public var htmlTruncated: LooseBool?
    public var attachments: [MailAttachment]?
    /// The message's size in bytes, as the server keeps it.
    public var size: Int64?
    /// hearthd 0.126.0: the header section as received (folded lines kept, LF line ends), the same as `[{name, value}]`
    /// unfolded and decoded, and every MIME part (`MailPart`). nil from an older suite.
    public var headers: String?
    public var headersList: [MailHeaderField]?
    public var parts: [MailPart]?
    /// The address lines already read by the suite (hearthd 0.139.0: `from_parsed`, `to_list`, `cc_list`,
    /// `reply_to_list`); nil from an older suite, which the app reads itself (`AddressList`).
    public var fromParsed: NamedAddress?
    public var toList: [NamedAddress]?
    public var ccList: [NamedAddress]?
    public var replyToList: [NamedAddress]?

    /// An address line's people: the suite's list when it sent one, else the header read leniently (a name with a
    /// comma stays whole).
    public func recipients(_ list: KeyPath<MailMessage, [NamedAddress]?>, _ header: KeyPath<MailMessage, String?>) -> [NamedAddress] {
        if let l = self[keyPath: list] { return l }
        return AddressList.parse(self[keyPath: header] ?? "").mailboxes
    }

    /// The attachments a person sees as files: every part but the images the HTML shows -- by the suite's one rule,
    /// `inline` with a `content_id` (hearthd 0.124.0: also a part marked attachment that the HTML references by `cid:`).
    /// A message shown as text only (no HTML) lists every part.
    public var fileAttachments: [MailAttachment] {
        let atts = attachments ?? []
        guard let html, !html.isEmpty else { return atts }
        return atts.filter { !$0.isShownByHTML }
    }
}

extension MailAttachment {
    /// An image the HTML shows by its Content-ID: `inline` and a `content_id` (the suite decides; hearthd 0.124.0).
    public var isShownByHTML: Bool { isInline && !(contentId ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
}

public struct SendMailRequest: Codable, Sendable, Hashable {
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var text: String
    public var from: String?
    public var inReplyTo: String?
    /// Whether the person chose the From (true) or the app only defaulted it (false): a chosen From is sent as it is,
    /// a defaulted one may be taken over by the suite's reply identity (`from_chosen`, hearthd 0.120.0). nil: not sent.
    public var fromChosen: Bool?
    public init(to: [String], cc: [String] = [], bcc: [String] = [], subject: String, text: String, from: String? = nil, inReplyTo: String? = nil, fromChosen: Bool? = nil) {
        self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.text = text; self.from = from; self.inReplyTo = inReplyTo
        self.fromChosen = fromChosen
    }
}

public struct SendMailResult: Codable, Sendable, Hashable {
    public var messageId: String?
    public var from: String?
    public var fromChosen: LooseBool?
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
    /// A message's UID (mail hits); the other kinds' `uid` is a text (a contact's, an event's): `uidText`.
    public var uid: Int64?
    /// The handle the hit's own ability takes (hearthd 0.120.0): a note's or a drive item's number, a contact's or an
    /// event's uid -- as text, whichever the suite sent.
    public var handle: String?
    public var uidText: String?
    public var mailbox: String?
    public var calendarId: String?
    public var file: String?
    public var bookId: String?
    /// The source an AI answer's cited hit came from (mail, notes, files, calendar, contacts).
    public var source: String?

    enum CodingKeys: String, CodingKey {
        case kind, title, snippet, when, url, folder, uid, handle = "id", mailbox, calendarId, file, bookId, source
    }

    public init(kind: String? = nil, title: String? = nil, snippet: String? = nil, when: String? = nil, url: String? = nil,
                folder: String? = nil, uid: Int64? = nil, handle: String? = nil, mailbox: String? = nil,
                calendarId: String? = nil, file: String? = nil, bookId: String? = nil, uidText: String? = nil) {
        self.kind = kind; self.title = title; self.snippet = snippet; self.when = when; self.url = url; self.folder = folder
        self.uid = uid; self.handle = handle; self.mailbox = mailbox; self.calendarId = calendarId; self.file = file
        self.bookId = bookId; self.uidText = uidText ?? uid.map(String.init)
    }

    /// Every field read loosely: a number or a text, whichever the suite sent (a contact's uid is text, a message's a number).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ k: CodingKeys) -> String? {
            if let s = try? c.decode(String.self, forKey: k) { return s }
            if let i = try? c.decode(Int64.self, forKey: k) { return String(i) }
            if let d = try? c.decode(Double.self, forKey: k) { return String(Int64(d)) }
            return nil
        }
        kind = text(.kind); title = text(.title); snippet = text(.snippet); when = text(.when); url = text(.url)
        folder = text(.folder); handle = text(.handle); mailbox = text(.mailbox); calendarId = text(.calendarId)
        file = text(.file); bookId = text(.bookId); source = text(.source)
        uidText = text(.uid)
        uid = uidText.flatMap { Int64($0) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(kind, forKey: .kind); try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(snippet, forKey: .snippet); try c.encodeIfPresent(when, forKey: .when)
        try c.encodeIfPresent(url, forKey: .url); try c.encodeIfPresent(folder, forKey: .folder)
        if let uid { try c.encode(uid, forKey: .uid) } else { try c.encodeIfPresent(uidText, forKey: .uid) }
        try c.encodeIfPresent(handle, forKey: .handle); try c.encodeIfPresent(mailbox, forKey: .mailbox)
        try c.encodeIfPresent(calendarId, forKey: .calendarId); try c.encodeIfPresent(file, forKey: .file)
        try c.encodeIfPresent(bookId, forKey: .bookId); try c.encodeIfPresent(source, forKey: .source)
    }

    /// The message a mail hit names: the fields, else `_mbox`/`_uid` of its webmail link.
    public var mailTarget: (mailbox: String, uid: Int64)? {
        var box = mailbox ?? folder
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
    /// Ask's answer (`ai=1`, hearthd 0.120.0).
    public var answer: SearchAIAnswer?
}

/// The AI's answer to a search with `ai=1`: `state` answered | off_topic | capped | busy | error, the words, the hits it
/// rests on (each with its `source`).
public struct SearchAIAnswer: Codable, Sendable, Hashable {
    public var state: String?
    public var answer: String?
    public var cited: [SearchHit]?
    public var queries: JSONValue?

    /// What to show when there is no answer in words.
    public var stateWords: String? {
        switch state {
        case "answered", nil: return nil
        case "off_topic": return String(localized: "The AI answers questions about your own mail, notes, files, calendar and contacts only.")
        case "capped": return String(localized: "The AI has answered as many questions as the suite allows today. Try again tomorrow.")
        case "busy": return String(localized: "The AI is busy. Try again in a moment.")
        default: return String(localized: "The AI could not answer this time.")
        }
    }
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
    /// An upload's answer (hearthd 0.124.0): the name it came with, and whether the suite gave it another.
    public var requestedName: String?
    public var renamed: LooseBool?
    public var wasRenamed: Bool { renamed?.wrappedValue ?? false }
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
    /// Each file that went in with the name it got (hearthd 0.124.0: `requested_name`, `renamed`).
    public var items: [DriveItem]?
    public var onConflict: String?
}

public struct UploadStartRequest: Codable, Sendable {
    public var parentId: Int64?
    public var name: String
    public var size: Int64
    public var sha256: String?
    /// What the finish does with a name already there (hearthd 0.124.0): replace, rename or fail; nil: not sent.
    public var onConflict: String?
    public init(parentId: Int64?, name: String, size: Int64, sha256: String?, onConflict: String? = nil) {
        self.parentId = parentId; self.name = name; self.size = size; self.sha256 = sha256; self.onConflict = onConflict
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
