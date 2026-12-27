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

    static func reply(to m: MailMessage) -> ComposeDraft {
        let subject = m.subject ?? ""
        return ComposeDraft(
            to: Addresses.address(m.replyTo) ?? m.fromAddress ?? Addresses.address(m.from) ?? "",
            subject: subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)",
            body: "\n\n" + String(localized: "On \(HearthDate.long(m.date)), \(m.from ?? "") wrote:") + "\n" + quote(m.text ?? ""),
            inReplyTo: m.messageId)
    }

    static func forward(_ m: MailMessage) -> ComposeDraft {
        let subject = m.subject ?? ""
        let head = String(localized: "-------- Forwarded message --------\nFrom: \(m.from ?? "")\nDate: \(HearthDate.long(m.date))\nSubject: \(subject)\nTo: \(m.to ?? "")")
        return ComposeDraft(subject: subject.lowercased().hasPrefix("fwd:") ? subject : "Fwd: \(subject)", body: "\n\n\(head)\n\n\(m.text ?? "")")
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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // several accounts attached: say which one it goes out from
                    if model.accounts.count > 1, let from = model.active?.label {
                        LabeledContent("From", value: from).accessibilityIdentifier("composeFrom")
                    }
                    field("To", text: $draft.to, id: "toField")
                    field("Cc", text: $draft.cc, id: "ccField")
                    field("Bcc", text: $draft.bcc, id: "bccField")
                    TextField("Subject", text: $draft.subject).accessibilityIdentifier("subjectField")
                }
                .hearthRow()
                Section {
                    TextEditor(text: $draft.body)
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
                if let error { ErrorLine(message: error).hearthRow() }
                if let savedNote { Text(savedNote).font(.footnote).foregroundStyle(Theme.secondaryText).hearthRow() }
            }
            .hearthList()
            .navigationTitle(draft.inReplyTo != nil ? "Reply" : "New message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { Task { await send() } }
                        .disabled(working || Addresses.split(draft.to).isEmpty)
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
        }
        .interactiveDismissDisabled(working)
    }

    private func field(_ label: LocalizedStringKey, text: Binding<String>, id: String) -> some View {
        TextField(label, text: text)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier(id)
    }

    private func copyIn(_ u: URL) -> URL? {
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(u.lastPathComponent)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try FileManager.default.copyItem(at: u, to: dest); return dest } catch { self.error = error.localizedDescription; return nil }
    }

    private var request: SendMailRequest {
        SendMailRequest(to: Addresses.split(draft.to), cc: Addresses.split(draft.cc), bcc: Addresses.split(draft.bcc),
                        subject: draft.subject, text: draft.body, inReplyTo: draft.inReplyTo)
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
            let r = try await api.draftSave(DraftSaveRequest(uid: draft.draftUid, to: request.to, cc: request.cc, bcc: request.bcc, subject: draft.subject, text: draft.body, inReplyTo: draft.inReplyTo))
            draft.draftUid = r.uid
            savedNote = String(localized: "Saved in \(r.mailbox ?? "Drafts").")
            error = nil
            model.refreshTick += 1
        } catch { self.error = shownMessage(error) }
    }
}
