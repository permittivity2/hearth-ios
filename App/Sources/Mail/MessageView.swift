import SwiftUI
import QuickLook
import SafariServices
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
    /// A footer link of the account's own suite, handled in the app (`FooterLink`).
    @State private var footer: FooterSheet?
    /// 0.8.0: the HTML's height, images loaded for this message, the text shown instead of the HTML.
    @State private var htmlHeight: CGFloat = 60
    /// 0.10.0: remote content allowed for this opening (Allow / Allow once), the sender found in the contacts (Remote
    /// content: From my contacts), the HTML prepared for the web view and whether it was prepared allowed.
    @State private var allowedOnce = false
    @State private var contactOK = false
    @State private var prepared: Prepared?
    /// The text instead of the HTML for this message (nil: Settings' "Show messages as").
    @State private var plain: Bool?
    @State private var showDetails = false
    @State private var showHeaders = false
    @State private var showSource = false
    @State private var linkCheck: LinkCheck.Checked?
    @State private var remoteCount: Int?
    @State private var working: String?
    @State private var saver = AttachmentSaver()
    @State private var sharing: Shareable?
    @State private var inlineCache: [String: (Data, String)] = [:]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            if let m = message {
                VStack(alignment: .leading, spacing: 14) {
                    Text(m.subject?.isEmpty == false ? m.subject! : String(localized: "(no subject)")).font(.title2.bold())
                        .accessibilityIdentifier("messageSubject")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.from ?? "").font(.subheadline.weight(.semibold))
                        // the people by name, each whole (a name with a comma -- Outlook's "Gardner, Jeff" -- stays one)
                        let to = m.recipients(\.toList, \.to), cc = m.recipients(\.ccList, \.cc)
                        if !to.isEmpty { Text("To \(people(to))").font(.caption).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("messageTo") }
                        else if let raw = m.to, !raw.isEmpty { Text("To \(raw)").font(.caption).foregroundStyle(Theme.secondaryText) }
                        if !cc.isEmpty { Text("Cc \(people(cc))").font(.caption).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("messageCc") }
                        Text(HearthDate.long(m.date)).font(.caption).foregroundStyle(Theme.secondaryText)
                        // Roundcube's links under the sender: Details, Headers, Plain text / HTML
                        HStack(spacing: 18) {
                            Button(showDetails ? "Hide details" : "Details") { showDetails.toggle() }
                                .accessibilityIdentifier("detailsLink")
                            Button("Headers") { showHeaders = true }
                                .accessibilityIdentifier("headersLink")
                            if m.html?.isEmpty == false {
                                Button(showsPlain ? "HTML" : "Plain text") { plain = !showsPlain }
                                    .accessibilityIdentifier("plainLink")
                            }
                        }
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.borderless)
                        .tint(Theme.tint)
                        .padding(.top, 2)
                        if showDetails { MessageDetails(m: m) }
                    }
                    if let error { ErrorLine(message: error) }
                    if let working { HStack { ProgressView(); Text(working).font(.footnote) }.accessibilityIdentifier("messageWorking") }
                    if !m.fileAttachments.isEmpty { attachments(m) }
                    if let html = m.html, !html.isEmpty, !showsPlain {
                        htmlBody(m, html)
                    } else {
                        // links tappable: the suite's own (the block link, add to calendar) open in the app, others the browser
                        Text(Self.linked(m.text ?? "")).textSelection(.enabled).font(.body)
                            .tint(Theme.tint)
                            .accessibilityIdentifier("messageText")
                            .environment(\.openURL, OpenURLAction { url in handle(url, in: m) })
                    }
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
                        if m.html?.isEmpty == false {
                            Button { plain = !showsPlain } label: {
                                Label(showsPlain ? "Show as formatted" : "Show as plain text", systemImage: showsPlain ? "doc.richtext" : "text.alignleft")
                            }
                            .accessibilityIdentifier("plainToggle")
                        }
                        // the entire email (hearthd 0.126.0's mail-raw): the source, the .eml, forwarded whole
                        if model.index.hasMailRaw {
                            Button { showSource = true } label: { Label("View source", systemImage: "chevron.left.forwardslash.chevron.right") }
                                .accessibilityIdentifier("viewSourceButton")
                            Button { Task { await shareEml(m) } } label: { Label("Save as .eml", systemImage: "square.and.arrow.down") }
                                .accessibilityIdentifier("saveEmlButton")
                            if model.index.mailSendTakesFiles {
                                Button { Task { await forwardAsAttachment(m) } } label: { Label("Forward as attachment", systemImage: "paperclip") }
                                    .accessibilityIdentifier("forwardAsAttachmentButton")
                            }
                        }
                        Button(role: .destructive) { Task { await trash() } } label: { Label("Trash", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More").accessibilityIdentifier("messageMore")
                }
            }
        }
        .quickLookPreview($preview)
        .sheet(item: $sharing) { s in
            ActivityView(items: s.items).presentationDetents([.medium, .large]).ignoresSafeArea()
        }
        .alert("Saved to Drive", isPresented: Binding(get: { saver.saved != nil }, set: { if !$0 { saver.saved = nil } }), presenting: saver.saved) { saved in
            // a switch to the Drive tab at that folder: not a screen pushed over the message
            Button("Open in Drive") { model.openDrive(saved.chain) }.accessibilityIdentifier("openInDriveButton")
            Button("OK", role: .cancel) {}
        } message: { saved in Text(saved.words) }
        .sheet(item: $footer) { f in
            switch f.kind {
            case .block: BlockFromMessageSheet(message: f.message, link: f.url)
            case .calendar: AddToCalendarSheet(message: f.message, link: f.url)
            case .web: SafariSheet(url: f.url).ignoresSafeArea()
            }
        }
        .sheet(item: $linkCheck) { LinkCheckSheet(checked: $0) }
        .sheet(isPresented: $showHeaders) { if let m = message { HeadersSheet(message: m, mailbox: mailbox) } }
        .sheet(isPresented: $showSource) { if let m = message { SourceSheet(message: m, mailbox: mailbox) } }
        .confirmationDialog("Move to", isPresented: $moving) {
            ForEach(folders.filter { $0.name != mailbox }, id: \.name) { f in
                Button(f.name) { Task { await move(to: f.name) } }
            }
        }
        .task { await load() }
    }

    /// The text with its web and mail addresses as links.
    static func linked(_ text: String) -> AttributedString {
        var a = AttributedString(text)
        for (r, url) in text.linkedRanges() {
            guard let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) else { continue }
            a[lo..<hi].link = url
            a[lo..<hi].underlineStyle = .single
        }
        return a
    }

    /// A tapped link: the current account's suite in the app (the block link with block-address, add to calendar with
    /// the calendar, any other page of it in the app's web sheet), a mail address in a new message, the rest the browser.
    /// "Ann Other <ann@x.org>; Gardner, Jeff <a@b.org>": semicolons between people, so a comma in a name reads as one.
    private func people(_ list: [NamedAddress]) -> String {
        list.map { p in p.name.map { "\($0) <\(p.address)>" } ?? p.address }.joined(separator: "; ")
    }

    private func handle(_ url: URL, in m: MailMessage) -> OpenURLAction.Result {
        switch FooterLink.classify(url, baseDomain: model.baseDomain) {
        case .block: footer = FooterSheet(kind: .block, url: url, message: m)
        case .calendar: footer = FooterSheet(kind: .calendar, url: url, message: m)
        case .suite(let u): footer = FooterSheet(kind: .web, url: u, message: m)
        case .mail(let to): compose = ComposeDraft(to: to)
        case .external:
            // a web link that leaves the suite: its real host and the address without its tracking first
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .systemAction }
            linkCheck = LinkCheck.check(url.absoluteString)
        }
        return .handled
    }

    /// The text (Settings' "Show messages as", or this message's switch).
    private var showsPlain: Bool { plain ?? (model.showAs == .text) }

    /// The message as an .eml through the share sheet (Save to Files, AirDrop, another mail program).
    private func shareEml(_ m: MailMessage) async {
        guard let api = model.api else { return }
        working = String(localized: "Getting the message")
        defer { working = nil }
        do { sharing = Shareable(items: [try await RawMessage.fetch(api: api, message: m, mailbox: mailbox)]) }
        catch { self.error = shownMessage(error) }
    }

    /// Forward as attachment: the message as received (mail-raw) as a file of a new message, `<subject>.eml`,
    /// message/rfc822.
    private func forwardAsAttachment(_ m: MailMessage) async {
        guard let api = model.api else { return }
        working = String(localized: "Getting the message")
        defer { working = nil }
        do {
            let url = try await RawMessage.fetch(api: api, message: m, mailbox: mailbox)
            var d = ComposeDraft.forward(m)
            d.body = ""
            d.files = [url]
            compose = d
        } catch { self.error = shownMessage(error) }
    }

    /// The attachments a person sees as files (not the images the HTML shows): Open (Quick Look), Download (iOS's
    /// share sheet: Save to Files, AirDrop, another app), Save to Drive; Save all to Drive for several.
    private func attachments(_ m: MailMessage) -> some View {
        let atts = m.fileAttachments
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(atts) { a in
                HStack(spacing: 14) {
                    Button { Task { await open(a) } } label: {
                        HStack {
                            Image(systemName: "paperclip")
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.name ?? String(localized: "attachment \(a.index)")).lineLimit(1)
                                Text(Bytes.format(a.size)).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer(minLength: 4)
                            if downloading == a.index { ProgressView() }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("attachment-\(a.index)")
                    Button { Task { await open(a) } } label: { Image(systemName: "eye") }
                        .accessibilityLabel("Open").accessibilityIdentifier("attachmentOpen-\(a.index)")
                    Button { Task { await download(a) } } label: { Image(systemName: "square.and.arrow.down") }
                        .accessibilityLabel("Download").accessibilityIdentifier("attachmentDownload-\(a.index)")
                    if model.index.canUpload {
                        Button { Task { await saver.save([a], uid: uid, mailbox: mailbox, model: model) } } label: { Image(systemName: "externaldrive.badge.plus") }
                            .accessibilityLabel("Save to Drive").accessibilityIdentifier("attachmentToDrive-\(a.index)")
                            .disabled(saver.busy != nil)
                    }
                }
                .buttonStyle(.borderless)
            }
            if model.index.canUpload {
                if atts.count > 1 {
                    Button { Task { await saver.save(atts, uid: uid, mailbox: mailbox, model: model) } } label: {
                        Label("Save all to Drive", systemImage: "externaldrive.badge.plus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(saver.busy != nil)
                    .accessibilityIdentifier("saveAllToDrive")
                }
                Text("Saved into \(model.attachmentFolderName) (Settings, Attachment folder).").font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            if let busy = saver.busy {
                HStack { ProgressView(value: saver.progress).frame(maxWidth: 140); Text(busy).font(.footnote).lineLimit(1) }
                    .accessibilityIdentifier("attachmentProgress")
            }
            if let e = saver.error { ErrorLine(message: e).accessibilityIdentifier("attachmentError") }
        }
        .card()
    }

    /// The HTML the way Roundcube shows it (0.10.0): prepared by `HTMLMail.prepare`; when the mail's remote content
    /// is blocked, the amber bar with Allow and Always allow from <sender>. Remote content loads by itself as Settings'
    /// "Remote content" says (never / from my contacts / from trusted senders / always).
    private func htmlBody(_ m: MailMessage, _ html: String) -> some View {
        let sender = HTMLMail.senderKey(m)
        let account = model.active?.id ?? "-"
        let trusted = RemoteImages.allowed(sender, account: account)
        let allowed = allowedOnce || contactOK || RemoteContent.allowedWithoutContacts(model.remotePolicy, trusted: trusted)
        let dark = scheme == .dark
        var counter: (@MainActor (Int) -> Void)? = nil
        if Self.countsRemote { counter = { @MainActor n in remoteCount = n } }
        let prepKey = "\(allowed)|\(dark)|\(html.count)|\(html.hashValue)"
        let contactKey = "\(m.uid)|\(model.remotePolicy.rawValue)"
        let policy = model.remotePolicy
        return VStack(alignment: .leading, spacing: 10) {
            if let p = prepared, p.mail.blocked, !p.allowed {
                RemoteContentBanner(sender: sender, allowOnce: { allowedOnce = true }, allowAlways: { s in
                    RemoteImages.allow(s, account: account)
                    allowedOnce = true
                })
            }
            if let p = prepared {
                HTMLMailView(document: p.mail.html, allowRemote: p.allowed,
                             inline: { cid in await inlineImage(cid, m) },
                             onLink: { url in _ = handle(url, in: m) },
                             onRemoteCount: counter,
                             height: $htmlHeight)
                    .frame(height: max(htmlHeight, 40))
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(20)
            }
            if Self.countsRemote {
                Text("Network requests: \(remoteCount.map(String.init) ?? "-")").font(.caption2).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("remoteRequestCount")
                Text("Blocking rules \(MailRules.state)").font(.caption2).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("remoteRulesState")
            }
            if m.htmlTruncated?.wrappedValue == true {
                Text("This message is long: the rest was cut. Show as plain text for all of its text.").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .task(id: prepKey) { await prepare(html, allowed: allowed, dark: dark) }
        .task(id: contactKey) {
            // From my contacts: the sender asked of the suite's contacts once (trusted senders need no asking)
            if let sender, RemoteContent.asksContacts(policy, trusted: trusted) {
                contactOK = await model.isContact(sender)
            }
        }
    }

    private func prepare(_ html: String, allowed: Bool, dark: Bool) async {
        let colours: HTMLMail.Colours? = dark ? .dark : nil
        let p = await Task.detached(priority: .userInitiated) { () -> PreparedMail in
            HTMLMail.prepare(html, allow: allowed, dark: colours)
        }.value
        prepared = Prepared(mail: p, allowed: allowed)
    }

    /// The prepared HTML and whether it was prepared with remote content allowed.
    struct Prepared { let mail: PreparedMail; let allowed: Bool }

    /// `-HearthCountRemote` (the UI tests): the page's network requests are counted and shown under it.
    static let countsRemote = ProcessInfo.processInfo.arguments.contains("-HearthCountRemote")

    /// An inline image's bytes by its Content-ID (mail-attachment by the part's index), kept while the message is open.
    private func inlineImage(_ cid: String, _ m: MailMessage) async -> (Data, String)? {
        if let hit = inlineCache[cid] { return hit }
        guard let api = model.api, let a = HTMLMail.attachment(for: cid, in: m.attachments ?? []) else { return nil }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("cid-\(uid)-\(a.index)")
        guard (try? await api.downloadAttachment(uid: uid, index: a.index, mailbox: mailbox, to: dest)) != nil,
              let data = try? Data(contentsOf: dest) else { return nil }
        try? FileManager.default.removeItem(at: dest)
        let hit = (data, a.type ?? "application/octet-stream")
        inlineCache[cid] = hit
        return hit
    }

    /// Download: iOS has no Downloads folder of its own; the file goes to the share sheet (Save to Files, AirDrop,
    /// another app). Open is its own button.
    private func download(_ a: MailAttachment) async {
        guard let api = model.api else { return }
        downloading = a.index
        defer { downloading = nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(Files.safeName(a.name ?? "attachment-\(a.index)"))
        do {
            _ = try await api.downloadAttachment(uid: uid, index: a.index, mailbox: mailbox, to: dest)
            sharing = Shareable(items: [dest])
        } catch { self.error = shownMessage(error) }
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
            // the open message's own calendar suggestions (a suite that answers them by message): the list's long
            // press then offers "Edit calendar entry" for it
            if model.index.hasCalendarSuggestions && model.index.suggestionsByMessage {
                _ = await model.suggestion(for: m, uid: uid, mailbox: mailbox)
            }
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
