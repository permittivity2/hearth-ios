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
        guard let ctx = active else { return }
        let to = ctx.mail.archiveFolder
        await move(uids: uids, from: mailbox, to: to, verb: String(localized: "archive"), archive: true)
    }

    /// To another folder (`mail-move`; the suite makes a folder that is missing); out of the list at once. Confirmed:
    /// "Archived" / "Moved to <folder>" with Undo over the tab bar; refused: put back, the suite's sentence in the
    /// list and in the bar.
    func move(uids: [Int64], from mailbox: String, to: String, verb: String? = nil, archive: Bool = false) async {
        guard let ctx = active else { return }
        let edits = uids.map { ctx.mail.begin(.move(to: to), uids: [$0], in: mailbox) }
        save(mailbox, ctx)
        await updateBadge()
        var failed: [String] = []
        var done: [(MailEdit, MailMoveResult)] = []
        for e in edits {
            do { let r = try await ctx.api.mailMove(uid: e.uids[0], mailbox: mailbox, to: to); ctx.mail.confirm(e); done.append((e, r)) }
            catch { ctx.mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, ctx, failed: failed, total: edits.count, verb: verb ?? String(localized: "move"))
        ctx.cache.remove(Cache.mailKey(to))   // its copy lacks them; the next visit asks the suite
        ctx.mail.pages[to] = nil
        if ctx.mail.folder(to) == nil { await loadFolders(ctx) }   // mail-move made it: the menus show it now
        offerUndo(ctx, done, from: mailbox, to: to, archive: archive, failed: failed.count)
    }

    /// To the Trash (`mail-delete`; from the Trash, gone for good); out of the list at once; Undo as for a move
    /// (not for a message gone for good).
    func delete(uids: [Int64], from mailbox: String) async {
        guard let ctx = active else { return }
        let to = ctx.mail.trashFolder(from: mailbox)
        let edits = uids.map { ctx.mail.begin(.move(to: to), uids: [$0], in: mailbox) }
        save(mailbox, ctx)
        await updateBadge()
        var failed: [String] = []
        var done: [(MailEdit, MailMoveResult)] = []
        for e in edits {
            do { let r = try await ctx.api.mailDelete(uid: e.uids[0], mailbox: mailbox); ctx.mail.confirm(e); done.append((e, r)) }
            catch { ctx.mail.revert(e); failed.append(userMessage(error)) }
        }
        finish(mailbox, ctx, failed: failed, total: edits.count, verb: String(localized: "delete"))
        if let to { ctx.cache.remove(Cache.mailKey(to)); ctx.mail.pages[to] = nil }
        if to == nil || done.contains(where: { $0.1.deleted }) {
            if !done.isEmpty && failed.isEmpty && ctx.id == active?.id {
                mailBar = MailBar(words: done.count == 1 ? String(localized: "Deleted for good") : String(localized: "\(done.count) deleted for good"))
            }
            return
        }
        let trash = done.first?.1.to ?? to ?? "Trash"
        if ctx.mail.folder(trash) == nil { await loadFolders(ctx) }
        offerUndo(ctx, done, from: mailbox, to: trash, archive: false, failed: failed.count)
    }

    /// The bar after a move: the words, and Undo when the suite told each message's new UID (an older suite, or a
    /// server that does not tell: no Undo). A refusal is said there too (the list says it as well).
    private func offerUndo(_ ctx: AccountContext, _ done: [(MailEdit, MailMoveResult)], from: String, to: String, archive: Bool, failed: Int) {
        guard ctx.id == active?.id else { return }
        if failed > 0 {
            mailBar = MailBar(words: ctx.mailNotice ?? String(localized: "Could not move \(failed) messages."), isError: true)
            return
        }
        guard !done.isEmpty else { return }
        let words = MoveWords.done(archive: archive, count: done.count, to: to)
        let back: [MailBar.Moved] = done.compactMap { e, r in
            guard let nu = r.newUid else { return nil }
            return MailBar.Moved(newUid: nu, header: e.before.first)
        }
        let dest = done.first?.1.to ?? to
        let undo = back.count == done.count ? MailBar.Undo(accountId: ctx.id, from: from, to: dest, moved: back) : nil
        mailBar = MailBar(words: words, undo: undo)
    }

    /// Undo: each message moved back from where it went (`mail-move` of its new UID); shown again at once under the
    /// UID the suite gives it there (the list scrolls to it); a refusal in the suite's words.
    func undo(_ u: MailBar.Undo) async {
        mailBar = nil
        guard let ctx = accounts.first(where: { $0.id == u.accountId }) else { return }
        var failed: [String] = []
        var reload = false
        var shown: Int64?
        for m in u.moved {
            do {
                let r = try await ctx.api.mailMove(uid: m.newUid, mailbox: u.to, to: u.from)
                if let nu = r.newUid, var h = m.header {
                    h.uid = nu
                    ctx.mail.putBack(h, in: u.from, from: u.to)
                    shown = max(shown ?? nu, nu)
                } else { reload = true }
            } catch { failed.append(userMessage(error)) }
        }
        ctx.cache.remove(Cache.mailKey(u.to)); ctx.mail.pages[u.to] = nil
        save(u.from, ctx)
        await updateBadge()
        if let first = failed.first {
            let what = u.moved.count == 1 ? String(localized: "the message") : String(localized: "\(failed.count) of \(u.moved.count) messages")
            let words = String(localized: "Could not put back \(what): \(first). It stays in \(u.to).")
            ctx.mailNotice = words
            if ctx.id == active?.id { mailBar = MailBar(words: words, isError: true) }
        }
        if ctx.id == active?.id {
            if reload { refreshTick += 1 }
            if let shown { mailReveal = MailSelection(mailbox: u.from, uid: shown) }
        }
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

/// The bar over the tab bar after a move: "Archived" with Undo, or a refusal in the suite's words.
struct MailBar: Identifiable, Equatable {
    struct Moved: Equatable { let newUid: Int64; let header: MailHeader? }
    struct Undo: Equatable { let accountId: String; let from: String; let to: String; let moved: [Moved] }
    let id = UUID()
    let words: String
    var undo: Undo?
    var isError = false
}
