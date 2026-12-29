import SwiftUI
import QuickLook
import HearthAPI
import HearthCache

/// One message: the headers, the text, the attachments (saved to Downloads and opened in Quick Look), and reply,
/// forward, flag, unread, move, trash.
struct MessageView: View {
    @Environment(AppModel.self) private var model
    let mailbox: String
    let uid: Int64
    let folders: [Mailbox]
    @Binding var compose: ComposeDraft?
    let onGone: () -> Void

    @State private var message: MailMessage?
    @State private var error: String?
    @State private var preview: URL?
    @State private var downloading: Int?
    @State private var moving = false

    var body: some View {
        ScrollView {
            if let m = message {
                VStack(alignment: .leading, spacing: 14) {
                    Text(m.subject?.isEmpty == false ? m.subject! : String(localized: "(no subject)")).font(.title2.bold())
                        .accessibilityIdentifier("messageSubject")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.from ?? "").font(.subheadline.weight(.semibold))
                        if let to = m.to { Text("To \(to)").font(.caption).foregroundStyle(Theme.secondaryText) }
                        if let cc = m.cc, !cc.isEmpty { Text("Cc \(cc)").font(.caption).foregroundStyle(Theme.secondaryText) }
                        Text(HearthDate.long(m.date)).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    if let error { ErrorLine(message: error) }
                    if let atts = m.attachments, !atts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(atts) { a in
                                Button { Task { await open(a) } } label: {
                                    HStack {
                                        Image(systemName: "paperclip")
                                        Text(a.name ?? String(localized: "attachment \(a.index)")).lineLimit(1)
                                        Spacer()
                                        if downloading == a.index { ProgressView() } else { Text(Bytes.format(a.size)).font(.caption).foregroundStyle(Theme.secondaryText) }
                                    }
                                }
                                .accessibilityIdentifier("attachment-\(a.index)")
                            }
                        }
                        .card()
                    }
                    Text(m.text ?? "").textSelection(.enabled).font(.body)
                        .accessibilityIdentifier("messageText")
                }
                .padding()
                .frame(maxWidth: 820, alignment: .leading)
            } else if let error {
                ErrorLine(message: error).padding()
            } else {
                ProgressView().padding(40)
            }
        }
        .background(Theme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let m = message {
                // on top: the tab bar holds the bottom edge
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { compose = .reply(to: m) } label: { Image(systemName: "arrowshape.turn.up.left") }
                        .accessibilityLabel("Reply").accessibilityIdentifier("replyButton")
                    Button { compose = .forward(m) } label: { Image(systemName: "arrowshape.turn.up.right") }
                        .accessibilityLabel("Forward").accessibilityIdentifier("forwardButton")
                    Menu {
                        Button { compose = .replyAll(to: m, identities: model.active?.fromIdentities) } label: {
                            Label("Reply all", systemImage: "arrowshape.turn.up.left.2")
                        }
                        .accessibilityIdentifier("replyAllButton")
                        Button { Task { await flag(m) } } label: {
                            Label((m.flags?.flagged ?? false) ? "Unflag" : "Flag", systemImage: "flag")
                        }
                        Button { Task { await markUnread() } } label: { Label("Mark unread", systemImage: "envelope.badge") }
                        if mailbox != model.mail.archiveFolder {
                            Button { Task { await archive() } } label: { Label("Archive", systemImage: "archivebox") }
                        }
                        Button { moving = true } label: { Label("Move", systemImage: "folder") }
                        Button(role: .destructive) { Task { await trash() } } label: { Label("Trash", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More").accessibilityIdentifier("messageMore")
                }
            }
        }
        .quickLookPreview($preview)
        .confirmationDialog("Move to", isPresented: $moving) {
            ForEach(folders.filter { $0.name != mailbox }, id: \.name) { f in
                Button(f.name) { Task { await move(to: f.name) } }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let key = Cache.messageKey(mailbox, uid)
        if let cached = model.cache.get(key, as: MailMessage.self) { message = cached.value }
        guard let api = model.api else { return }
        // read at once: the list's dot and the counts move now, the suite's answer confirms it
        let edit = model.opened(uid: uid, in: mailbox, wasUnread: nil)
        do {
            let m = try await api.mailRead(uid: uid, mailbox: mailbox, markSeen: true)
            message = m
            error = nil
            model.cache.put(key, m)
            model.openedConfirmed(edit, ok: true)
        } catch {
            self.error = shownMessage(error)
            model.openedConfirmed(edit, ok: false)
        }
    }

    private func open(_ a: MailAttachment) async {
        guard let api = model.api else { return }
        downloading = a.index
        defer { downloading = nil }
        let dest = Files.downloads.appendingPathComponent(Files.safeName(a.name ?? "attachment-\(a.index)"))
        do {
            _ = try await api.downloadAttachment(uid: uid, index: a.index, mailbox: mailbox, to: dest)
            preview = dest
        } catch { self.error = shownMessage(error) }
    }

    private func flag(_ m: MailMessage) async {
        guard let api = model.api else { return }
        let now = !(m.flags?.flagged ?? false)
        do {
            try await api.mailFlag(uid: uid, mailbox: mailbox, flagged: now)
            message?.flags = MailFlags(seen: true, flagged: now)
        } catch { self.error = shownMessage(error) }
    }

    // back to the list at once; the list shows the change already, and puts it back with a sentence if the suite says no
    private func markUnread() async {
        onGone()
        await model.setSeen(false, uids: [uid], in: mailbox)
    }

    private func move(to: String) async {
        onGone()
        await model.move(uids: [uid], from: mailbox, to: to)
    }

    private func archive() async {
        onGone()
        await model.archive(uids: [uid], from: mailbox)
    }

    private func trash() async {
        onGone()
        await model.delete(uids: [uid], from: mailbox)
    }
}
