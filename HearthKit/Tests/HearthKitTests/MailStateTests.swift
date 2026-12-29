import Testing
import Foundation
@testable import HearthAPI
@testable import HearthCache

@Suite struct MailStateTests {
    func state() -> MailState {
        let unread = MailFlags(seen: false), read = MailFlags(seen: true)
        return MailState(
            folders: [Mailbox(name: "INBOX", role: "inbox", messages: 3, unseen: 2), Mailbox(name: "Archive", role: "archive", messages: 0, unseen: 0),
                      Mailbox(name: "Trash", role: "trash", messages: 1, unseen: 0)],
            pages: ["INBOX": MailPage(mailbox: "INBOX", items: [MailHeader(uid: 3, flags: unread), MailHeader(uid: 2, flags: read), MailHeader(uid: 1, flags: unread)])])
    }

    @Test func readingMovesTheCountAtOnce() {
        var s = state()
        #expect(s.inboxUnread == 2)
        let e = s.begin(.seen(true), uids: [3], in: "INBOX")
        #expect(s.inboxUnread == 1)
        #expect(s.items("INBOX").first { $0.uid == 3 }?.isSeen == true)
        s.confirm(e)
        #expect(s.pending.isEmpty)
        #expect(s.inboxUnread == 1)
    }

    @Test func markingWhatIsAlreadyReadCountsNothing() {
        var s = state()
        s.begin(.seen(true), uids: [2, 3], in: "INBOX")
        #expect(s.inboxUnread == 1)
        s.begin(.seen(false), uids: [1, 2, 3], in: "INBOX")
        #expect(s.inboxUnread == 3)
    }

    @Test func aRefusalPutsItBack() {
        var s = state()
        let e = s.begin(.seen(true), uids: [3, 1], in: "INBOX")
        #expect(s.inboxUnread == 0)
        s.revert(e)
        #expect(s.inboxUnread == 2)
        #expect(s.items("INBOX").filter { !$0.isSeen }.map(\.uid) == [3, 1])
        s.revert(e)   // twice is once
        #expect(s.inboxUnread == 2)
    }

    @Test func archiveLeavesTheListAtOnceAndComesBackOnRefusal() {
        var s = state()
        let e = s.begin(.move(to: s.archiveFolder), uids: [3, 2], in: "INBOX")
        #expect(s.items("INBOX").map(\.uid) == [1])
        #expect(s.folder("INBOX")?.messages == 1 && s.folder("INBOX")?.unseen == 1)
        #expect(s.folder("Archive")?.messages == 2 && s.folder("Archive")?.unseen == 1)
        s.revert(e)
        #expect(s.items("INBOX").map(\.uid) == [3, 2, 1])
        #expect(s.folder("INBOX")?.messages == 3 && s.folder("INBOX")?.unseen == 2)
        #expect(s.folder("Archive")?.messages == 0 && s.folder("Archive")?.unseen == 0)
    }

    @Test func aSlowAnswerDoesNotBringAMovedMessageBack() {
        var s = state()
        let e = s.begin(.move(to: "Archive"), uids: [3], in: "INBOX")
        s.begin(.seen(true), uids: [1], in: "INBOX")
        // the suite's page was read before the move went through
        s.merge(page: MailPage(mailbox: "INBOX", items: [MailHeader(uid: 3), MailHeader(uid: 2), MailHeader(uid: 1)]), for: "INBOX")
        #expect(s.items("INBOX").map(\.uid) == [2, 1])
        #expect(s.items("INBOX").first { $0.uid == 1 }?.isSeen == true)
        // its folder counts are older than ours while the change is in flight
        s.merge(folders: [Mailbox(name: "INBOX", role: "inbox", messages: 3, unseen: 2), Mailbox(name: "Archive", role: "archive", messages: 0, unseen: 0)])
        #expect(s.inboxUnread == 0)
        s.confirm(e)
        s.merge(folders: [Mailbox(name: "INBOX", role: "inbox", messages: 2, unseen: 0)])
        #expect(s.folders.count == 1 && s.inboxUnread == 0)
    }

    @Test func anAnswerAskedBeforeTheConfirmationDoesNotBringItBack() {
        var s = state()
        let asked = Date()
        let e = s.begin(.move(to: "Trash"), uids: [3], in: "INBOX")
        s.confirm(e, at: asked.addingTimeInterval(1))
        // the page was asked for before the suite confirmed, and answers after
        s.merge(page: MailPage(mailbox: "INBOX", items: [MailHeader(uid: 3), MailHeader(uid: 2)]), for: "INBOX", askedAt: asked)
        #expect(s.items("INBOX").map(\.uid) == [2])
        s.merge(folders: [Mailbox(name: "INBOX", role: "inbox", messages: 3, unseen: 2)], askedAt: asked)
        #expect(s.inboxUnread == 1)
        // a page asked for after it is the truth for the rest -- but a UID the suite confirmed moved out of the
        // folder never comes back (0.9.0: a server that has not caught up answered it once)
        s.merge(page: MailPage(mailbox: "INBOX", items: [MailHeader(uid: 4), MailHeader(uid: 3), MailHeader(uid: 2)]), for: "INBOX", askedAt: asked.addingTimeInterval(2))
        #expect(s.items("INBOX").map(\.uid) == [4, 2])
        s.merge(folders: [Mailbox(name: "INBOX", role: "inbox", messages: 2, unseen: 0)], askedAt: asked.addingTimeInterval(2))
        #expect(s.inboxUnread == 0)
    }

    @Test func folderNames() {
        let s = state()
        #expect(s.archiveFolder == "Archive")
        #expect(s.trashFolder(from: "INBOX") == "Trash")
        #expect(s.trashFolder(from: "Trash") == nil)
        let bare = MailState(folders: [Mailbox(name: "INBOX")])
        #expect(bare.archiveFolder == "Archive")
        #expect(bare.inboxUnread == 0)
    }

    @Test func messageOpenedFromASearchStillCounts() {
        var s = state()
        s.begin(.seen(true), uids: [99], in: "INBOX", unreadOutsideList: 1)
        #expect(s.inboxUnread == 1)
    }

    @Test func appearanceDefaultsToTheSystem() {
        #expect(Appearance(stored: nil) == .system)
        #expect(Appearance(stored: "nonsense") == .system)
        #expect(Appearance(stored: "dark") == .dark)
        #expect(Appearance(stored: "light") == .light)
    }
}

@Suite struct SearchTargetTests {
    @Test func whereAHitLeads() {
        #expect(SearchHit(kind: "note", url: "https://notes.example.org/n/12").target == .note(id: 12))
        #expect(SearchHit(kind: "file", url: "https://drive.example.org/d/57").target == .file(id: 57))
        #expect(SearchHit(kind: "folder", url: "https://drive.example.org/f/9").target == .folder(id: 9))
        #expect(SearchHit(kind: "mail", url: "https://mail.example.org/?_task=mail&_mbox=INBOX&_uid=4&_action=show", folder: "INBOX", uid: 4).target == .mail(mailbox: "INBOX", uid: 4))
        #expect(SearchHit(kind: "event", url: "https://calendar.example.org/ann/cal/x.ics").target == .event(calendar: "cal", file: "x.ics"))   // 0.6.0: opens in the app
        #expect(SearchHit(kind: "file", url: "https://drive.example.org/d/Photos/a.jpg").target == .web(URL(string: "https://drive.example.org/d/Photos/a.jpg")!))
        #expect(SearchHit(kind: "contact").target == .none)
    }

    @Test func snippetAsPlainText() {
        #expect(SearchHit(snippet: "the <b>butter</b> &amp; jam &lt;3").plainSnippet == "the butter & jam <3")
    }
}
