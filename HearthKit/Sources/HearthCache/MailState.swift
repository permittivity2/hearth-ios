import Foundation
import HearthAPI

/// One change the person made to the mail and the app showed at once, before the suite confirmed it: read or unread,
/// or out of the folder (moved, archived, trashed). It keeps the headers as they were, so a refusal puts them back.
public struct MailEdit: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// Marked read (true) or unread (false).
        case seen(Bool)
        /// Out of the folder: into `to` (nil: gone for good, a delete from the Trash).
        case move(to: String?)
    }
    public let id: UUID
    public let mailbox: String
    public let kind: Kind
    public let uids: [Int64]
    /// The headers of `uids` the list held before the change (a message opened from a search may have none).
    public let before: [MailHeader]
    /// For a message the list did not hold: whether it was unread, if the caller knows (the count still follows).
    public let unreadOutsideList: Int64
    /// When the suite said yes (a confirmed change is still laid over a page asked for before that moment).
    public var confirmedAt: Date?
}

/// The mail the app shows -- the folders with their counts and the pages of headers it holds -- and the changes in
/// flight. Every change is applied here first (the list and the counts move at once), then confirmed when the suite
/// says yes or reverted when it says no; a page the suite answers meanwhile is merged with what is still in flight,
/// so a slow answer never brings back a message the person just moved.
public struct MailState: Sendable, Equatable {
    public var folders: [Mailbox]
    public var pages: [String: MailPage]
    public private(set) var pending: [MailEdit] = []
    /// Changes the suite confirmed in the last minute: a page asked for before the confirmation may still show the
    /// message as it was, so they are laid over such a page too.
    public private(set) var recent: [MailEdit] = []
    static let recentWindow: TimeInterval = 60
    /// The messages the suite confirmed moved out of each folder (archived, trashed, moved), by UID. A UID is never
    /// given again in its folder, so a page the suite answers later -- asked before the move, answered after it,
    /// however slowly, or from a server that has not caught up -- never brings such a row back (Android 0.11.0 found
    /// that race; 0.9.0 closes it here too). The newest `movedMemory` per folder are kept.
    public private(set) var movedAway: [String: [Int64]] = [:]
    static let movedMemory = 2000

    public init(folders: [Mailbox] = [], pages: [String: MailPage] = [:]) {
        self.folders = folders
        self.pages = pages
    }

    // MARK: reading

    /// Whether the suite confirmed `uid` moved out of `mailbox` (it is not shown there again).
    public func wasMovedAway(_ uid: Int64, from mailbox: String) -> Bool { movedAway[mailbox]?.contains(uid) ?? false }

    /// A message put back into `mailbox` (an Undo) under its new UID: shown at once, newest first; the counts follow.
    public mutating func putBack(_ header: MailHeader, in mailbox: String, from: String?) {
        var page = pages[mailbox] ?? MailPage(mailbox: mailbox, items: [])
        guard !page.items.contains(where: { $0.uid == header.uid }) else { return }
        page.items.append(header)
        page.items.sort { $0.uid > $1.uid }
        pages[mailbox] = page
        let unread: Int64 = header.isSeen ? 0 : 1
        adjust(mailbox, messages: 1, unseen: unread)
        if let from { adjust(from, messages: -1, unseen: -unread) }
    }

    public func items(_ mailbox: String) -> [MailHeader] { pages[mailbox]?.items ?? [] }

    public func folder(_ name: String) -> Mailbox? { folders.first { $0.name == name } }

    /// The inbox's unread count (the tab's badge and the app icon's).
    public var inboxUnread: Int {
        let inbox = folders.first { $0.role == "inbox" } ?? folders.first { $0.name.uppercased() == "INBOX" }
        return Int(max(inbox?.unseen ?? 0, 0))
    }

    /// Where Archive puts a message: the folder whose role is archive, else one called Archive (mail-move makes it).
    public var archiveFolder: String { folders.first { $0.role == "archive" }?.name ?? "Archive" }
    /// Where a delete puts a message: the Trash; nil when `mailbox` is the Trash itself (a delete there is for good).
    public func trashFolder(from mailbox: String) -> String? {
        let trash = folders.first { $0.role == "trash" }?.name ?? "Trash"
        return mailbox == trash ? nil : trash
    }

    /// INBOX's unread count as the poll found it (an account not on screen keeps its count this way): taken unless a
    /// change is in flight; an inbox not listed yet is added with it.
    public mutating func noteInboxUnread(_ n: Int64) {
        guard pending.isEmpty else { return }
        if let i = folders.firstIndex(where: { $0.role == "inbox" }) ?? folders.firstIndex(where: { $0.name.uppercased() == "INBOX" }) {
            folders[i].unseen = max(n, 0)
        } else {
            folders.append(Mailbox(name: "INBOX", role: "inbox", unseen: max(n, 0)))
        }
    }

    // MARK: changes

    /// Applies a change at once and keeps it in flight; `unreadOutsideList` counts messages not in the list that the
    /// caller knows were unread (a message opened from a search marks it read too).
    @discardableResult
    public mutating func begin(_ kind: MailEdit.Kind, uids: [Int64], in mailbox: String, unreadOutsideList: Int64 = 0) -> MailEdit {
        let wanted = Set(uids)
        let before = items(mailbox).filter { wanted.contains($0.uid) }
        let edit = MailEdit(id: UUID(), mailbox: mailbox, kind: kind, uids: uids, before: before, unreadOutsideList: unreadOutsideList)
        apply(edit)
        pending.append(edit)
        return edit
    }

    /// The suite said yes: nothing to undo any more.
    public mutating func confirm(_ edit: MailEdit, at now: Date = Date()) {
        guard let i = pending.firstIndex(where: { $0.id == edit.id }) else { return }
        var e = pending.remove(at: i)
        e.confirmedAt = now
        if case .move = e.kind {
            var m = movedAway[e.mailbox] ?? []
            m.append(contentsOf: e.uids)
            if m.count > Self.movedMemory { m.removeFirst(m.count - Self.movedMemory) }
            movedAway[e.mailbox] = m
        }
        recent.removeAll { ($0.confirmedAt ?? now) < now.addingTimeInterval(-Self.recentWindow) }
        recent.append(e)
    }

    /// The changes to lay over an answer the suite gave to a question asked at `askedAt`: those in flight, and
    /// those confirmed after it was asked.
    func overlay(askedAt: Date) -> [MailEdit] {
        pending + recent.filter { ($0.confirmedAt ?? .distantPast) > askedAt }
    }

    /// The suite said no: the headers and counts as they were.
    public mutating func revert(_ edit: MailEdit) {
        guard pending.contains(where: { $0.id == edit.id }) else { return }
        pending.removeAll { $0.id == edit.id }
        switch edit.kind {
        case .seen(let seen):
            let changed = edit.before.filter { $0.isSeen != seen }
            for h in changed { update(edit.mailbox, uid: h.uid) { $0.flags = h.flags } }
            adjust(edit.mailbox, unseen: (seen ? 1 : -1) * (Int64(changed.count) + edit.unreadOutsideList))
        case .move(let to):
            var page = pages[edit.mailbox] ?? MailPage(mailbox: edit.mailbox, items: [])
            let present = Set(page.items.map(\.uid))
            page.items += edit.before.filter { !present.contains($0.uid) }
            page.items.sort { $0.uid > $1.uid }
            pages[edit.mailbox] = page
            let n = Int64(edit.before.count), unread = Int64(edit.before.filter { !$0.isSeen }.count) + edit.unreadOutsideList
            adjust(edit.mailbox, messages: n, unseen: unread)
            if let to { adjust(to, messages: -n, unseen: -unread) }
        }
    }

    /// A page as the suite answered it (asked at `askedAt`), with the changes in flight or confirmed since laid over it.
    public mutating func merge(page: MailPage, for mailbox: String, askedAt: Date = .distantFuture) {
        var p = page
        if let gone = movedAway[mailbox], !gone.isEmpty {
            let g = Set(gone)
            p.items.removeAll { g.contains($0.uid) }
        }
        for e in overlay(askedAt: askedAt) where e.mailbox == mailbox {
            let uids = Set(e.uids)
            switch e.kind {
            case .seen(let seen):
                for i in p.items.indices where uids.contains(p.items[i].uid) {
                    var f = p.items[i].flags ?? MailFlags()
                    f.seen = seen
                    p.items[i].flags = f
                }
            case .move:
                p.items.removeAll { uids.contains($0.uid) }
            }
        }
        pages[mailbox] = p
    }

    /// The folder list as the suite answered it (asked at `askedAt`; its counts are the truth once nothing is in
    /// flight and nothing was confirmed after it was asked).
    public mutating func merge(folders fresh: [Mailbox], askedAt: Date = .distantFuture) {
        let over = overlay(askedAt: askedAt)
        guard over.isEmpty else {
            // keep our counts for the folders such a change touches
            let touched = Set(over.flatMap { e -> [String] in
                if case .move(let to?) = e.kind { return [e.mailbox, to] }
                return [e.mailbox]
            })
            folders = fresh.map { f in touched.contains(f.name) ? (folder(f.name) ?? f) : f }
            return
        }
        folders = fresh
    }

    private mutating func apply(_ edit: MailEdit) {
        switch edit.kind {
        case .seen(let seen):
            let changed = edit.before.filter { $0.isSeen != seen }
            for h in changed {
                update(edit.mailbox, uid: h.uid) {
                    var f = $0.flags ?? MailFlags()
                    f.seen = seen
                    $0.flags = f
                }
            }
            adjust(edit.mailbox, unseen: (seen ? -1 : 1) * (Int64(changed.count) + edit.unreadOutsideList))
        case .move(let to):
            let uids = Set(edit.uids)
            pages[edit.mailbox]?.items.removeAll { uids.contains($0.uid) }
            let n = Int64(edit.before.count), unread = Int64(edit.before.filter { !$0.isSeen }.count) + edit.unreadOutsideList
            adjust(edit.mailbox, messages: -n, unseen: -unread)
            if let to { adjust(to, messages: n, unseen: unread) }
        }
    }

    private mutating func update(_ mailbox: String, uid: Int64, _ f: (inout MailHeader) -> Void) {
        guard let i = pages[mailbox]?.items.firstIndex(where: { $0.uid == uid }) else { return }
        f(&pages[mailbox]!.items[i])
    }

    private mutating func adjust(_ mailbox: String, messages: Int64 = 0, unseen: Int64 = 0) {
        guard let i = folders.firstIndex(where: { $0.name == mailbox }) else { return }
        if messages != 0, let m = folders[i].messages { folders[i].messages = max(0, m + messages) }
        if unseen != 0 { folders[i].unseen = max(0, (folders[i].unseen ?? 0) + unseen) }
    }
}

/// Light, dark, or as the system is (the default).
public enum Appearance: String, Sendable, CaseIterable, Identifiable {
    case system, light, dark
    public var id: String { rawValue }
    public static let key = "appearance"
    public init(stored: String?) { self = stored.flatMap(Appearance.init(rawValue:)) ?? .system }
}
