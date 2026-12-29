import SwiftUI
import WebKit
import QuickLook
import HearthAPI

// 0.10.0: HTML mail the way Roundcube shows it -- the banner, the trusted senders, the outside-link check -- and the
// entire email: the raw headers, the source, the parts (hearthd 0.126.0). Hearth for Android 0.13.0 is the twin.

extension AppModel {
    /// Whether the sender is a card in the account's contacts (contacts-list `q=<address>`, matched on the card's
    /// addresses), asked once per address and account; false when the suite has no contacts or cannot be asked.
    func isContact(_ sender: String) async -> Bool {
        let account = active?.id ?? "-"
        let key = "\(account)|\(sender.lowercased())"
        if let known = contactSenders[key] { return known }
        guard let api, index.hasContacts else { return false }
        guard let page = try? await api.contactsList(q: sender, limit: 25) else { return false }
        let yes = RemoteContent.isContact(sender, in: page.items)
        contactSenders[key] = yes
        return yes
    }
}

extension RemoteImages {
    /// The trusted senders of an account, as added.
    static func list(account: String) -> [String] { UserDefaults.standard.stringArray(forKey: key(account)) ?? [] }
    static func forget(_ sender: String, account: String) {
        UserDefaults.standard.set(list(account: account).filter { $0 != sender }, forKey: key(account))
    }
}

/// The content rule list a mail's web view carries until remote content is allowed (`HTMLMail.blockRules`), compiled
/// once.
@MainActor
enum MailRules {
    private static var compiled: WKContentRuleList?
    private(set) static var failed = false
    /// For the UI tests: whether the rule list compiled.
    static var state: String { compiled != nil ? "compiled" : (failed ? "failed" : "not yet") }

    static func get() async -> WKContentRuleList? {
        if let compiled { return compiled }
        if failed { return nil }
        let list: WKContentRuleList? = await withCheckedContinuation { (c: CheckedContinuation<WKContentRuleList?, Never>) in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "hearth-mail-remote-block", encodedContentRuleList: HTMLMail.blockRules) { list, _ in
                nonisolated(unsafe) let l = list
                c.resume(returning: l)
            }
        }
        if list == nil { failed = true }
        compiled = list
        return list
    }
}

/// Roundcube's bar over a mail whose remote content was blocked: amber, the sentence, Allow, and a menu with Allow
/// once / Always allow from <sender>.
struct RemoteContentBanner: View {
    let sender: String?
    let allowOnce: () -> Void
    let allowAlways: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.shield").foregroundStyle(ink)
            Text("To protect your privacy remote content has been blocked.")
                .font(.footnote).foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("remoteContentText")
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                Button("Allow", action: allowOnce)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .accessibilityIdentifier("remoteAllowButton")
                Divider().frame(height: 20)
                Menu {
                    Button("Allow once", action: allowOnce).accessibilityIdentifier("remoteAllowOnce")
                    if let sender {
                        Button { allowAlways(sender) } label: { Text("Always allow from \(sender)") }
                            .accessibilityIdentifier("remoteAllowAlways")
                    }
                } label: {
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 6)
                }
                .accessibilityLabel("More ways to allow")
                .accessibilityIdentifier("remoteAllowMenu")
            }
            .foregroundStyle(ink)
            .background(RoundedRectangle(cornerRadius: 6).stroke(ink.opacity(0.45)))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(edge))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remoteContentBanner")
    }

    // Roundcube's amber (#fef893-ish): light amber with dark ink; on a dark phone a deep amber with light ink
    private var fill: Color { scheme == .dark ? Color(red: 0.36, green: 0.29, blue: 0.05) : Color(red: 1.0, green: 0.95, blue: 0.72) }
    private var edge: Color { scheme == .dark ? Color(red: 0.62, green: 0.50, blue: 0.12) : Color(red: 0.90, green: 0.78, blue: 0.35) }
    private var ink: Color { scheme == .dark ? Color(red: 1.0, green: 0.93, blue: 0.70) : Color(red: 0.36, green: 0.27, blue: 0.0) }
}

/// A link that leaves the suite: its real host, the address with the tracking taken off; Open, Open as is, Cancel.
struct LinkCheckSheet: View {
    let checked: LinkCheck.Checked
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("This link goes to").font(.footnote).foregroundStyle(Theme.secondaryText)
                        Text(checked.host.isEmpty ? checked.cleaned : checked.host).font(.title2.bold())
                            .lineLimit(2).minimumScaleFactor(0.6)
                            .accessibilityIdentifier("linkHost")
                        if !checked.secure {
                            Label("Not a secure (https) address", systemImage: "lock.open").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Text(checked.cleaned).font(.footnote.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("linkAddress")
                    if !checked.removed.isEmpty {
                        Text("Tracking taken off: \(checked.removed.joined(separator: ", "))").font(.caption).foregroundStyle(Theme.secondaryText)
                            .accessibilityIdentifier("linkTrackingRemoved")
                    }
                }
                .hearthRow()
                Section {
                    Button { go(checked.cleaned) } label: { Label("Open", systemImage: "safari") }
                        .accessibilityIdentifier("linkOpen")
                    if !checked.removed.isEmpty {
                        Button { go(checked.original) } label: { Label("Open as is", systemImage: "link") }
                            .accessibilityIdentifier("linkOpenAsIs")
                    }
                    Button("Cancel", role: .cancel) { dismiss() }.accessibilityIdentifier("linkCancel")
                }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Open this link?")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func go(_ s: String) {
        dismiss()
        if let u = URL(string: s) { openURL(u) }
    }
}

/// The message's details under the sender (Roundcube's "Details"): who, to whom, when.
struct MessageDetails: View {
    let m: MailMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("From", m.from)
            row("To", m.to)
            row("Cc", m.cc)
            row("Reply-To", m.replyTo)
            row("Date", m.date.map { HearthDate.long($0) })
            row("Delivered-To", m.deliveredTo)
            row("Size", m.size.map { Bytes.format($0) })
        }
        .font(.caption)
        .textSelection(.enabled)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.secondaryText.opacity(0.08)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("messageDetails")
    }

    @ViewBuilder private func row(_ k: LocalizedStringKey, _ v: String?) -> some View {
        if let v, !v.trimmingCharacters(in: .whitespaces).isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(k).foregroundStyle(Theme.secondaryText).frame(width: 92, alignment: .leading)
                Text(v)
            }
        }
    }
}

/// The header section as received (mail-read's `headers`, or mail-headers): monospace, searchable, copyable. An
/// older suite: the fields mail-read answers, said so.
struct HeadersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let message: MailMessage
    let mailbox: String
    @State private var block: String?
    @State private var query = ""
    @State private var copied = false
    @State private var asked = false
    /// As received (the block) or decoded (`headers_list`: unfolded, encoded words decoded).
    @State private var decoded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let list = message.headersList, !list.isEmpty {
                        Picker("Headers", selection: $decoded) {
                            Text("As received").tag(false)
                            Text("Decoded").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("headersMode")
                    }
                    if let block {
                        let source = decoded ? (message.headersList ?? []).map { "\($0.name): \($0.value)" }.joined(separator: "\n") : block
                        let shown = MailHeaders.filter(source, query)
                        Text(shown.isEmpty ? String(localized: "No header line holds \u{201C}\(query)\u{201D}.") : shown)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("headersText")
                    } else if !asked {
                        ProgressView().padding(30)
                    } else {
                        Text("This suite gives no header block: these are the fields the app has.").font(.footnote).foregroundStyle(Theme.secondaryText)
                        Text(fallback).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                            .accessibilityIdentifier("headersText")
                    }
                }
                .padding()
            }
            .background(Theme.background)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find in the headers")
            .navigationTitle("Headers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("headersDone") }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        UIPasteboard.general.string = block ?? fallback
                        copied = true
                    } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .accessibilityIdentifier("headersCopy")
                }
            }
            .task { await load() }
        }
    }

    private var fallback: String { MailHeaders.lines(message).map { "\($0.0): \($0.1)" }.joined(separator: "\n") }

    private func load() async {
        defer { asked = true }
        if let b = message.rawHeaders { block = b; return }
        guard let api = model.api, model.index.hasMailHeaders,
              let h = try? await api.mailHeaders(uid: message.uid, mailbox: mailbox) else { return }
        block = h.rawHeaders
    }
}

/// The message as received (mail-raw): monospace text, its MIME parts (mail-part opens one), Share / Save as .eml.
struct SourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let message: MailMessage
    let mailbox: String
    @State private var file: URL?
    @State private var text: String?
    @State private var cut = false
    @State private var error: String?
    @State private var preview: URL?
    @State private var opening: String?
    @State private var verified: Bool?

    static let shownLimit = 512 * 1024

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let error { ErrorLine(message: error) }
                    if let parts = message.parts, !parts.isEmpty, model.index.hasMailPart {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Parts").font(.subheadline.weight(.semibold))
                            ForEach(parts) { p in
                                Button { Task { await open(p) } } label: {
                                    HStack(spacing: 8) {
                                        Text(p.id).font(.caption.monospaced()).foregroundStyle(Theme.secondaryText)
                                        Text(p.filename ?? p.type ?? "part").font(.footnote).lineLimit(1)
                                        if let r = p.role { Text(r).font(.caption2).foregroundStyle(Theme.secondaryText) }
                                        Spacer(minLength: 4)
                                        if opening == p.id { ProgressView() }
                                        else if let s = p.size { Text(Bytes.format(s)).font(.caption2).foregroundStyle(Theme.secondaryText) }
                                    }
                                    .padding(.leading, CGFloat(p.depth) * 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .disabled(p.role == "multipart" || p.size == nil)
                                .accessibilityIdentifier("sourcePart-\(p.id)")
                            }
                        }
                        .card()
                    }
                    if let text {
                        if let file {
                            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
                            Text(verified == true ? "\(Bytes.format(size)) \u{00B7} SHA-256 matches the suite's" : "\(Bytes.format(size))")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("sourceSize")
                        }
                        if cut { Text("The first 512 KB are shown; Share has the whole message.").font(.caption).foregroundStyle(Theme.secondaryText) }
                        Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("sourceText")
                    } else if error == nil {
                        ProgressView().padding(30)
                    }
                }
                .padding()
            }
            .background(Theme.background)
            .navigationTitle("Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("sourceDone") }
                if let file {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: file, preview: SharePreview(file.lastPathComponent)) { Label("Share .eml", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("sourceShare")
                    }
                }
            }
            .quickLookPreview($preview)
            .task { await load() }
        }
    }

    private func load() async {
        guard let api = model.api else { return }
        do {
            let url = try await RawMessage.fetch(api: api, message: message, mailbox: mailbox)
            verified = RawMessage.lastVerified
            file = url
            let data = (try? Data(contentsOf: url)) ?? Data()
            cut = data.count > Self.shownLimit
            text = String(decoding: data.prefix(Self.shownLimit), as: UTF8.self)
        } catch { self.error = shownMessage(error) }
    }

    private func open(_ p: MailPart) async {
        guard let api = model.api else { return }
        opening = p.id
        defer { opening = nil }
        let ext = p.type.flatMap { UTTypeLookup.ext($0) } ?? "bin"
        let name = Files.safeName(p.filename ?? "part-\(p.id).\(ext)")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("part-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            let dest = dir.appendingPathComponent(name)
            _ = try await api.mailPart(uid: message.uid, mailbox: mailbox, id: p.id, to: dest)
            preview = dest
        } catch { self.error = shownMessage(error) }
    }
}

/// The message as an .eml on the device (mail-raw), named as the suite names it; its SHA-256 compared with the one the
/// suite sends (`X-Hearth-Sha256`): a mismatch is refused, `verified` says whether there was one to compare.
enum RawMessage {
    nonisolated(unsafe) static var lastVerified: Bool?

    @MainActor
    static func fetch(api: SuiteAPI, message: MailMessage, mailbox: String) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eml-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent("message.eml")
        let info = try await api.mailRaw(uid: message.uid, mailbox: mailbox, to: tmp)
        lastVerified = nil
        if let want = info.sha256, !want.isEmpty {
            let got = try FileDigest.sha256(tmp)
            guard got == want else {
                try? FileManager.default.removeItem(at: dir)
                throw APIError(status: 0, message: String(localized: "The message came incomplete (its SHA-256 is not the suite's): try again."))
            }
            lastVerified = true
        }
        let name = Files.safeName(EmlName.of(subject: message.subject, uid: message.uid, suite: info.fileName))
        let dest = dir.appendingPathComponent(name)
        if dest != tmp { try FileManager.default.moveItem(at: tmp, to: dest) }
        return dest
    }
}

/// Settings > Mail: reading > Trusted senders: the senders whose remote content loads at once (this account, this
/// device); Remove takes one off.
struct TrustedSendersView: View {
    @Environment(AppModel.self) private var model
    @State private var senders: [String] = []

    var body: some View {
        List {
            Section {
                if senders.isEmpty {
                    Text("No trusted sender yet. \u{201C}Always allow from\u{201D} on a message's bar adds its sender.").foregroundStyle(Theme.secondaryText)
                        .accessibilityIdentifier("trustedSendersEmpty")
                }
                ForEach(senders, id: \.self) { s in
                    HStack {
                        Text(s).lineLimit(1).truncationMode(.middle).accessibilityIdentifier("trustedSender-\(s)")
                        Spacer()
                        Button("Remove", role: .destructive) { remove(s) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("trustedRemove-\(s)")
                    }
                }
            } footer: {
                Text("Their mail loads its pictures, styles and fonts without asking (Remote content: From trusted senders or From my contacts).")
            }
            .hearthRow()
        }
        .hearthList()
        .navigationTitle("Trusted senders")
        .onAppear { senders = RemoteImages.list(account: account) }
    }

    private var account: String { model.active?.id ?? "-" }
    private func remove(_ s: String) {
        RemoteImages.forget(s, account: account)
        senders = RemoteImages.list(account: account)
    }
}
