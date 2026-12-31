import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import HearthAPI
import HearthCache

/// What the editor holds: a new message, a reply, a forward or a saved draft.
struct ComposeDraft: Identifiable, Hashable {
    let id = UUID()
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    var body = ""
    var inReplyTo: String?
    var draftUid: Int64?
    /// The address it goes out from; nil until the compose knows the account's (`ReplyFrom`).
    var from: String?
    /// The person picked the From (or a saved draft carried one): kept as it is, never picked again.
    var fromChosen = false
    /// Where the original went (a reply or a forward), for the From it defaults to.
    var original: Recipients?
    /// Files attached from the start (Forward as attachment: the message's .eml).
    var files: [URL] = []

    /// `replyFrom`: the suite's own answer (mail-read's `reply_from`, hearthd 0.120.0), the default when present.
    struct Recipients: Hashable { var originalTo, to, cc, deliveredTo: String?; var replyFrom: String? = nil }

    static func recipients(of m: MailMessage) -> Recipients {
        Recipients(originalTo: m.originalTo, to: m.to, cc: m.cc, deliveredTo: m.deliveredTo, replyFrom: m.replyFrom)
    }

    static func reply(to m: MailMessage) -> ComposeDraft {
        let subject = m.subject ?? ""
        return ComposeDraft(
            to: Addresses.address(m.replyTo) ?? m.fromAddress ?? Addresses.address(m.from) ?? "",
            subject: subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)",
            body: "\n\n" + String(localized: "On \(HearthDate.long(m.date)), \(m.from ?? "") wrote:") + "\n" + quote(m.text ?? ""),
            inReplyTo: m.messageId, original: recipients(of: m))
    }

    /// Reply all: the sender, and everyone else the original went to (To and Cc), less the account's own addresses
    /// (the one it came to goes back as the From).
    static func replyAll(to m: MailMessage, identities ids: MailIdentities?) -> ComposeDraft {
        var d = reply(to: m)
        let r = ReplyFrom.replyAll(sender: d.to, to: m.to, cc: m.cc, identities: ids)
        d.to = r.to.joined(separator: ", ")
        d.cc = r.cc.joined(separator: ", ")
        return d
    }

    static func forward(_ m: MailMessage) -> ComposeDraft {
        let subject = m.subject ?? ""
        let head = String(localized: "-------- Forwarded message --------\nFrom: \(m.from ?? "")\nDate: \(HearthDate.long(m.date))\nSubject: \(subject)\nTo: \(m.to ?? "")")
        return ComposeDraft(subject: subject.lowercased().hasPrefix("fwd:") ? subject : "Fwd: \(subject)", body: "\n\n\(head)\n\n\(m.text ?? "")",
                            original: recipients(of: m))
    }

    /// The From it defaults to: for a reply or a forward the suite's `reply_from` when it gave one, else the address
    /// the original was sent to when it is the account's, else (and for a new message) the account's own address. A
    /// From the person chose stays.
    mutating func settleFrom(_ ids: MailIdentities?, account: String?) {
        guard !fromChosen else { return }
        if let r = original?.replyFrom?.trimmingCharacters(in: .whitespaces), !r.isEmpty {
            from = r
        } else if let o = original {
            from = ReplyFrom.pick(originalTo: o.originalTo, to: o.to, cc: o.cc, deliveredTo: o.deliveredTo, identities: ids, fallback: account)
        } else {
            from = ids?.default ?? account
        }
    }

    static func quote(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
    }
}

struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ComposeDraft
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var photo: PhotosPickerItem?
    @State private var error: String?
    @State private var working = false
    @State private var savedNote: String?
    @State private var pickingFrom = false
    @FocusState private var focus: ComposeFocus?
    @State private var lookup = RecipientLookup()

    var body: some View {
        NavigationStack {
            Form {
                // a refusal on top, where it is seen (the suite's sentence as it is: a From not the account's names
                // what is allowed)
                if let error { Section { ErrorLine(message: error) }.hearthRow() }
                Section {
                    // the address it goes out from: a tap opens the account's addresses (and "Use another address")
                    Button { pickingFrom = true } label: {
                        HStack {
                            Text("From").foregroundStyle(Theme.secondaryText)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(draft.from ?? model.active?.address ?? "").lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(.primary)
                                // several accounts attached: say which one it goes out from
                                if model.accounts.count > 1, let label = model.active?.label {
                                    Text(label).font(.caption).foregroundStyle(Theme.secondaryText)
                                }
                            }
                            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        .contentShape(Rectangle())
                        // one element: "From", the address as its value (a Form row's button takes its label's)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("From"))
                        .accessibilityValue(Text(draft.from ?? model.active?.address ?? ""))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("composeFrom")
                    }
                    // each field keeps its place; the suggestions come in as rows under the one being typed in
                    field("To", text: $draft.to, id: "toField", slot: .to)
                    suggestions(.to)
                    invalidLine(.to)
                    field("Cc", text: $draft.cc, id: "ccField", slot: .cc)
                    suggestions(.cc)
                    invalidLine(.cc)
                    field("Bcc", text: $draft.bcc, id: "bccField", slot: .bcc)
                    suggestions(.bcc)
                    invalidLine(.bcc)
                    TextField("Subject", text: $draft.subject).accessibilityIdentifier("subjectField")
                        .focused($focus, equals: .subject)
                }
                .hearthRow()
                Section {
                    TextEditor(text: $draft.body)
                        .focused($focus, equals: .body)
                        .frame(minHeight: 220)
                        .accessibilityLabel("Message")
                        .accessibilityIdentifier("bodyField")
                }
                .hearthRow()
                Section("Attachments") {
                    ForEach(files, id: \.self) { f in
                        Label(f.lastPathComponent, systemImage: "paperclip")
                            .swipeActions { Button("Remove", role: .destructive) { files.removeAll { $0 == f } } }
                    }
                    if model.index.mailSendTakesFiles || model.index.abilities.isEmpty {
                        Button { importing = true } label: { Label("Attach a file", systemImage: "doc.badge.plus") }
                        PhotosPicker(selection: $photo, matching: .images) { Label("Attach a photo", systemImage: "photo") }
                    } else {
                        Text("This suite's mail takes no attachments from the app.").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                }
                .hearthRow()
                if let savedNote { Text(savedNote).font(.footnote).foregroundStyle(Theme.secondaryText).hearthRow() }
            }
            .hearthList()
            .navigationTitle(draft.inReplyTo != nil ? "Reply" : "New message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { Task { await send() } }
                        .disabled(working || !addressesOK)
                        .accessibilityIdentifier("sendButton")
                }
                if model.index.hasDrafts {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Save draft") { Task { await saveDraft() } }
                            .disabled(working || !files.isEmpty)
                            .accessibilityIdentifier("saveDraftButton")
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { for u in urls { if let c = copyIn(u) { files.append(c) } } }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photo-\(Int(Date().timeIntervalSince1970)).\(ext)")
                        try? data.write(to: u)
                        files.append(u)
                    }
                    photo = nil
                }
            }
            .sheet(isPresented: $pickingFrom) {
                if let ctx = model.active {
                    FromPicker(identities: ctx.fromIdentities, accountLabel: model.accounts.count > 1 ? ctx.label : nil,
                               current: draft.from ?? ctx.address) { chosen in
                        draft.from = chosen
                        draft.fromChosen = true
                        error = nil
                    }
                }
            }
            .onAppear {
                if files.isEmpty && !draft.files.isEmpty { files = draft.files; draft.files = [] }
            }
            // another field: its own suggestions or none (the keyboard going away keeps them, so a row can be tapped)
            .onChange(of: focus) { _, f in
                guard let f, f != lookup.slot else { return }
                lookup.clear()
                if f.takesSuggestions, !RecipientField.currentToken(text(f).wrappedValue).isEmpty { lookup.update(text(f).wrappedValue, slot: f, entered: entered(f), model: model) }
            }
            .onChange(of: lookup.items.count) { _, n in
                if n > 0, UIAccessibility.isVoiceOverRunning {
                    AccessibilityNotification.Announcement(n == 1 ? String(localized: "1 suggestion") : String(localized: "\(n) suggestions")).post()
                }
            }
            .task {
                // the copy (or the fallback) at once, then the suite's list
                guard let ctx = model.active else { return }
                draft.settleFrom(ctx.fromIdentities, account: ctx.address)
                await model.loadIdentities(ctx)
                draft.settleFrom(ctx.fromIdentities, account: ctx.address)
            }
        }
        .interactiveDismissDisabled(working)
    }

    private func field(_ label: LocalizedStringKey, text: Binding<String>, id: String, slot: ComposeFocus) -> some View {
        TextField(label, text: text)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focus, equals: slot)
            .submitLabel(.next)
            // Return takes the first suggestion (the keyboard stays in the field)
            .onSubmit { acceptFirst(slot) }
            .onChange(of: text.wrappedValue) { _, v in
                if focus == slot || lookup.slot == slot { lookup.update(v, slot: slot, entered: entered(slot), model: model) }
            }
            .accessibilityIdentifier(id)
    }

    /// Send goes when To has an address and no line holds something that is not one.
    private var addressesOK: Bool {
        let to = AddressList.parse(draft.to)
        return !to.mailboxes.isEmpty && to.invalid.isEmpty && AddressList.parse(draft.cc).invalid.isEmpty && AddressList.parse(draft.bcc).invalid.isEmpty
    }

    /// Under a line, once the keyboard has left it: what in it is not an address.
    @ViewBuilder private func invalidLine(_ slot: ComposeFocus) -> some View {
        let bad = AddressList.parse(text(slot).wrappedValue).invalid
        if !bad.isEmpty && focus != slot {
            Label(bad.count == 1 ? String(localized: "Not an address: \(bad[0])") : String(localized: "Not addresses: \(bad.joined(separator: " · "))"),
                  systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(Theme.danger)
                .accessibilityIdentifier("invalid-\(slot == .to ? "to" : slot == .cc ? "cc" : "bcc")")
        }
    }

    @ViewBuilder private func suggestions(_ slot: ComposeFocus) -> some View {
        if lookup.slot == slot, !lookup.items.isEmpty {
            RecipientSuggestionRows(items: lookup.items, field: slot) { accept($0, slot) }
        }
    }

    private func text(_ slot: ComposeFocus) -> Binding<String> {
        switch slot {
        case .cc: return $draft.cc
        case .bcc: return $draft.bcc
        default: return $draft.to
        }
    }

    /// The addresses already in the three fields (the one being typed left out), never suggested again.
    private func entered(_ slot: ComposeFocus) -> [String] {
        [ComposeFocus.to, .cc, .bcc].flatMap { f in
            f == slot ? RecipientField.entered(text(f).wrappedValue) : AddressList.parse(text(f).wrappedValue).addresses.map { $0.lowercased() }
        }
    }

    private func accept(_ s: RecipientSuggestion, _ slot: ComposeFocus) {
        let t = text(slot)
        lookup.clear()
        t.wrappedValue = RecipientField.accept(s.address, in: t.wrappedValue)
        focus = slot
    }

    private func acceptFirst(_ slot: ComposeFocus) {
        guard lookup.slot == slot, let first = lookup.items.first else { return }
        accept(first, slot)
        // Return may take the keyboard away: back into the field for the next address
        Task { @MainActor in focus = slot }
    }

    private func copyIn(_ u: URL) -> URL? {
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(u.lastPathComponent)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try FileManager.default.copyItem(at: u, to: dest); return dest } catch { self.error = error.localizedDescription; return nil }
    }

    private var request: SendMailRequest {
        // `from_chosen`: true when the person picked the From (sent as it is), false when the app only defaulted it
        // plain addresses, however the lines were typed or pasted (`Name <a@b>`, Outlook's `Gardner, Jeff <a@b>; ...`)
        SendMailRequest(to: AddressList.parse(draft.to).addresses, cc: AddressList.parse(draft.cc).addresses, bcc: AddressList.parse(draft.bcc).addresses,
                        subject: draft.subject, text: draft.body, from: draft.from, inReplyTo: draft.inReplyTo,
                        fromChosen: draft.from == nil ? nil : draft.fromChosen)
    }

    /// Into the outbox, then out at once when the network allows; offline it waits and goes when the network is back.
    private func send() async {
        working = true
        defer { working = false }
        // the account the message goes out from: the one on screen when Send was tapped
        guard let ctx = model.active else { return }
        do {
            try ctx.cache.enqueue(request, draftUid: draft.draftUid, files: files)
            await model.flushOutbox(ctx)
            if let refused = ctx.cache.outbox().last(where: { $0.refused }) {
                error = refused.lastError
                ctx.cache.removeFromOutbox(refused)
                ctx.refreshOutboxCount()
                return
            }
            dismiss()
        } catch { self.error = shownMessage(error) }
    }

    private func saveDraft() async {
        guard let api = model.api else { return }
        working = true
        defer { working = false }
        do {
            let r = try await api.draftSave(DraftSaveRequest(uid: draft.draftUid, to: request.to, cc: request.cc, bcc: request.bcc, subject: draft.subject, text: draft.body, from: draft.from, inReplyTo: draft.inReplyTo))
            draft.draftUid = r.uid
            savedNote = String(localized: "Saved in \(r.mailbox ?? "Drafts").")
            error = nil
            model.refreshTick += 1
        } catch { self.error = shownMessage(error) }
    }
}
