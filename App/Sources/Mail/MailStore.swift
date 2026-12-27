import SwiftUI
import UserNotifications
import HearthAPI
import HearthCache

/// The mail the screens share: folders with their counts and the pages of headers, in `AppModel.mail`. A change the
/// person makes (read, unread, archive, move, delete) shows at once -- the row, the folder's count, the tab's badge and
/// the app icon's -- and is kept in the copy on the device; then the suite is asked, one message at a time. What the
/// suite refuses is put back and said in `mailNotice`.
extension AppModel {
    // MARK: loading

    func loadFolders() async {
        if mail.folders.isEmpty, let cached = cache.get(Cache.mailboxesKey, as: [Mailbox].self) { mail.folders = cached.value }
        let asked = Date()
        guard let api, let fresh = try? await api.mailboxes() else { await updateBadge(); return }
        mail.merge(folders: fresh, askedAt: asked)
        cache.put(Cache.mailboxesKey, mail.folders)
        await updateBadge()
    }

    /// The device's copy of a folder when nothing is held yet: (shown, as of).
    func cachedPage(_ mailbox: String) -> Date? {
        guard let c = cache.get(Cache.mailKey(mailbox), as: MailPage.self) else { return nil }
        if mail.pages[mailbox] == nil { mail.merge(page: c.value, for: mailbox, askedAt: c.updated) }
        return c.updated
    }

    func keep(page: MailPage, for mailbox: String, askedAt: Date) {
        mail.merge(page: page, for: mailbox, askedAt: askedAt)
        save(mailbox)
    }

    func appendOlder(_ page: MailPage, for mailbox: String) {
        var p = mail.pages[mailbox] ?? MailPage(mailbox: mailbox, items: [])
        let have = Set(p.items.map(\.uid))
        p.items += page.items.filter { !have.contains($0.uid) }
        p.next = page.next
        mail.pages[mailbox] = p
    }

    private func save(_ mailbox: String) {
        if let p = mail.pages[mailbox] { cache.put(Cache.mailKey(mailbox), p) }
        cache.put(Cache.mailboxesKey, mail.folders)
    }

    // MARK: changes

    /// Read or unread, at once; then `mail-flag` per message.
    func setSeen(_ seen: Bool, uids: [Int64], in mailbox: String) async {
        guard let api else { return }
        let edits = uids.map { mail.begin(.seen(seen), uids: [$0], in: mailbox) }
        save(mailbox)
        await updateBadge()
        var failed: [String] = []
        for e in edits {
            do { try await api.mailFlag(uid: e.uids[0], mailbox: mailbox, seen: seen); mail.confirm(e) }
            catch { mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, failed: failed, total: edits.count, verb: seen ? String(localized: "mark read") : String(localized: "mark unread"))
    }

    /// A message opened: read at once (the list's dot, the counts); `mail-read seen=1` confirms it. `wasUnread` is for
    /// a message the list does not hold (opened from a search).
    func opened(uid: Int64, in mailbox: String, wasUnread: Bool?) -> MailEdit? {
        let inList = mail.items(mailbox).first { $0.uid == uid }
        if let inList, inList.isSeen { return nil }
        if inList == nil, wasUnread != true { return nil }
        let e = mail.begin(.seen(true), uids: [uid], in: mailbox, unreadOutsideList: inList == nil ? 1 : 0)
        save(mailbox)
        Task { await updateBadge() }
        return e
    }

    func openedConfirmed(_ e: MailEdit?, ok: Bool) {
        guard let e else { return }
        if ok { mail.confirm(e) } else { mail.revert(e); save(e.mailbox); Task { await updateBadge() } }
    }

    func archive(uids: [Int64], from mailbox: String) async {
        await move(uids: uids, from: mailbox, to: mail.archiveFolder, verb: String(localized: "archive"))
    }

    /// To another folder (`mail-move`); out of the list at once.
    func move(uids: [Int64], from mailbox: String, to: String, verb: String? = nil) async {
        guard let api else { return }
        let edits = uids.map { mail.begin(.move(to: to), uids: [$0], in: mailbox) }
        save(mailbox)
        await updateBadge()
        var failed: [String] = []
        for e in edits {
            do { try await api.mailMove(uid: e.uids[0], mailbox: mailbox, to: to); mail.confirm(e) }
            catch { mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, failed: failed, total: edits.count, verb: verb ?? String(localized: "move"))
        cache.remove(Cache.mailKey(to))   // its copy lacks them; the next visit asks the suite
        mail.pages[to] = nil
        if mail.folder(to) == nil { await loadFolders() }   // mail-move made it: the menus show it now
    }

    /// To the Trash (`mail-delete`; from the Trash, gone for good); out of the list at once.
    func delete(uids: [Int64], from mailbox: String) async {
        guard let api else { return }
        let to = mail.trashFolder(from: mailbox)
        let edits = uids.map { mail.begin(.move(to: to), uids: [$0], in: mailbox) }
        save(mailbox)
        await updateBadge()
        var failed: [String] = []
        for e in edits {
            do { try await api.mailDelete(uid: e.uids[0], mailbox: mailbox); mail.confirm(e) }
            catch { mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, failed: failed, total: edits.count, verb: String(localized: "delete"))
        if let to { cache.remove(Cache.mailKey(to)); mail.pages[to] = nil }
    }

    private func finish(_ mailbox: String, failed: [String], total: Int, verb: String) {
        save(mailbox)
        Task { await updateBadge() }
        guard let first = failed.first else { return }
        mailNotice = MailNotice.text(verb: verb, failed: failed.count, total: total, reason: first)
    }

    // MARK: the badge

    /// The inbox's unread count on the app icon (when notifications are allowed; the tab shows it always).
    func updateBadge() async {
        let n = phase == .signedIn ? mail.inboxUnread : 0
        try? await UNUserNotificationCenter.current().setBadgeCount(n)
    }
}

enum MailNotice {
    /// "Could not archive 2 of 3 messages: <the suite's sentence>. They are back in the list."
    static func text(verb: String, failed: Int, total: Int, reason: String) -> String {
        let what = total == 1 ? String(localized: "the message") : String(localized: "\(failed) of \(total) messages")
        return String(localized: "Could not \(verb) \(what): \(reason). Put back as it was.")
    }
}
