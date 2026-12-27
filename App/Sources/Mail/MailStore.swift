import SwiftUI
import UserNotifications
import HearthAPI
import HearthCache

/// The mail the screens share: folders with their counts and the pages of headers, in `AppModel.mail`. A change the
/// person makes (read, unread, archive, move, delete) shows at once -- the row, the folder's count, the tab's badge and
/// the app icon's -- and is kept in the copy on the device; then the suite is asked, one message at a time. What the
/// suite refuses is put back and said in `mailNotice`.
///
/// Each function works on the account that was active when it began (`AccountContext`), so a switch while the suite
/// answers never lands a change in another account's list.
extension AppModel {
    // MARK: loading

    func loadFolders() async {
        guard let ctx = active else { await updateBadge(); return }
        await loadFolders(ctx)
    }

    func loadFolders(_ ctx: AccountContext) async {
        if ctx.mail.folders.isEmpty, let cached = ctx.cache.get(Cache.mailboxesKey, as: [Mailbox].self) { ctx.mail.folders = cached.value }
        let asked = Date()
        guard let fresh = try? await ctx.api.mailboxes() else { await updateBadge(); return }
        ctx.mail.merge(folders: fresh, askedAt: asked)
        ctx.cache.put(Cache.mailboxesKey, ctx.mail.folders)
        await updateBadge()
    }

    /// The device's copy of a folder when nothing is held yet: (shown, as of).
    func cachedPage(_ mailbox: String) -> Date? {
        guard let ctx = active, let c = ctx.cache.get(Cache.mailKey(mailbox), as: MailPage.self) else { return nil }
        if ctx.mail.pages[mailbox] == nil { ctx.mail.merge(page: c.value, for: mailbox, askedAt: c.updated) }
        return c.updated
    }

    func keep(page: MailPage, for mailbox: String, askedAt: Date, in ctx: AccountContext? = nil) {
        guard let ctx = ctx ?? active else { return }
        ctx.mail.merge(page: page, for: mailbox, askedAt: askedAt)
        save(mailbox, ctx)
    }

    func appendOlder(_ page: MailPage, for mailbox: String) {
        guard let ctx = active else { return }
        var p = ctx.mail.pages[mailbox] ?? MailPage(mailbox: mailbox, items: [])
        let have = Set(p.items.map(\.uid))
        p.items += page.items.filter { !have.contains($0.uid) }
        p.next = page.next
        ctx.mail.pages[mailbox] = p
    }

    private func save(_ mailbox: String, _ ctx: AccountContext) {
        if let p = ctx.mail.pages[mailbox] { ctx.cache.put(Cache.mailKey(mailbox), p) }
        ctx.cache.put(Cache.mailboxesKey, ctx.mail.folders)
    }

    // MARK: changes

    /// Read or unread, at once; then `mail-flag` per message.
    func setSeen(_ seen: Bool, uids: [Int64], in mailbox: String) async {
        guard let ctx = active else { return }
        let edits = uids.map { ctx.mail.begin(.seen(seen), uids: [$0], in: mailbox) }
        save(mailbox, ctx)
        await updateBadge()
        var failed: [String] = []
        for e in edits {
            do { try await ctx.api.mailFlag(uid: e.uids[0], mailbox: mailbox, seen: seen); ctx.mail.confirm(e) }
            catch { ctx.mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, ctx, failed: failed, total: edits.count, verb: seen ? String(localized: "mark read") : String(localized: "mark unread"))
    }

    /// A message opened: read at once (the list's dot, the counts); `mail-read seen=1` confirms it. `wasUnread` is for
    /// a message the list does not hold (opened from a search).
    func opened(uid: Int64, in mailbox: String, wasUnread: Bool?) -> MailEdit? {
        guard let ctx = active else { return nil }
        let inList = ctx.mail.items(mailbox).first { $0.uid == uid }
        if let inList, inList.isSeen { return nil }
        if inList == nil, wasUnread != true { return nil }
        let e = ctx.mail.begin(.seen(true), uids: [uid], in: mailbox, unreadOutsideList: inList == nil ? 1 : 0)
        save(mailbox, ctx)
        Task { await updateBadge() }
        return e
    }

    func openedConfirmed(_ e: MailEdit?, ok: Bool) {
        guard let e, let ctx = accounts.first(where: { $0.mail.pending.contains(where: { $0.id == e.id }) }) else { return }
        if ok { ctx.mail.confirm(e) } else { ctx.mail.revert(e); save(e.mailbox, ctx); Task { await updateBadge() } }
    }

    func archive(uids: [Int64], from mailbox: String) async {
        await move(uids: uids, from: mailbox, to: mail.archiveFolder, verb: String(localized: "archive"))
    }

    /// To another folder (`mail-move`); out of the list at once.
    func move(uids: [Int64], from mailbox: String, to: String, verb: String? = nil) async {
        guard let ctx = active else { return }
        let edits = uids.map { ctx.mail.begin(.move(to: to), uids: [$0], in: mailbox) }
        save(mailbox, ctx)
        await updateBadge()
        var failed: [String] = []
        for e in edits {
            do { try await ctx.api.mailMove(uid: e.uids[0], mailbox: mailbox, to: to); ctx.mail.confirm(e) }
            catch { ctx.mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, ctx, failed: failed, total: edits.count, verb: verb ?? String(localized: "move"))
        ctx.cache.remove(Cache.mailKey(to))   // its copy lacks them; the next visit asks the suite
        ctx.mail.pages[to] = nil
        if ctx.mail.folder(to) == nil { await loadFolders(ctx) }   // mail-move made it: the menus show it now
    }

    /// To the Trash (`mail-delete`; from the Trash, gone for good); out of the list at once.
    func delete(uids: [Int64], from mailbox: String) async {
        guard let ctx = active else { return }
        let to = ctx.mail.trashFolder(from: mailbox)
        let edits = uids.map { ctx.mail.begin(.move(to: to), uids: [$0], in: mailbox) }
        save(mailbox, ctx)
        await updateBadge()
        var failed: [String] = []
        for e in edits {
            do { try await ctx.api.mailDelete(uid: e.uids[0], mailbox: mailbox); ctx.mail.confirm(e) }
            catch { ctx.mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, ctx, failed: failed, total: edits.count, verb: String(localized: "delete"))
        if let to { ctx.cache.remove(Cache.mailKey(to)); ctx.mail.pages[to] = nil }
    }

    private func finish(_ mailbox: String, _ ctx: AccountContext, failed: [String], total: Int, verb: String) {
        save(mailbox, ctx)
        Task { await updateBadge() }
        guard let first = failed.first else { return }
        ctx.mailNotice = MailNotice.text(verb: verb, failed: failed.count, total: total, reason: first)
    }

    // MARK: the badge

    /// Every attached account's INBOX unread count, added up, on the app icon (when notifications are allowed; the
    /// tab shows the active account's always, the red number by the account menu the others').
    func updateBadge() async {
        let n = phase == .signedIn ? unreadTotals.total : 0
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
