import SwiftUI
import HearthAPI
import HearthCache

/// The mail list's header control: the active account as `username@basedomain` (shortened when the header has no
/// room), a chevron, and -- when the other attached accounts have unread mail -- their total in red. The menu lists
/// every attached account with its unread count, the active one checked; its last item is Modify Hearth Domains.
struct AccountSwitcher: View {
    @Environment(AppModel.self) private var model
    /// The room the header leaves it (measured by the mail list).
    var maxWidth: CGFloat = .infinity

    var body: some View {
        let label = model.active?.label ?? ""
        let others = model.unreadTotals.others
        Menu {
            Section {
                ForEach(model.accounts) { ctx in
                    Button { model.switchTo(ctx.id) } label: {
                        if ctx.id == model.active?.id {
                            Label(ctx.label, systemImage: "checkmark")
                        } else {
                            Text(ctx.label)
                        }
                        Text(Self.unreadText(ctx.unread))
                    }
                    .accessibilityIdentifier("account-\(ctx.label)")
                }
            }
            Section {
                Button { model.signInError = nil; model.showModifyDomains = true } label: {
                    Label("Modify Hearth Domains", systemImage: "server.rack")
                }
                .accessibilityIdentifier("modifyDomains")
            }
        } label: {
            // the longest form that fits the room between the folder button and the buttons on the right
            Self.row(Self.fitting(label, others: others, in: maxWidth), others: others)
        }
        .accessibilityIdentifier("accountMenu")
        .accessibilityLabel(Text("Account \(label)"))
        .accessibilityValue(others > 0 ? Text("\(others) unread in other accounts") : Text(""))
    }

    static func row(_ text: String, others: Int) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: text).font(.subheadline.weight(.semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            if others > 0 {
                Text("\(others)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.red))
                    .accessibilityIdentifier("othersUnread")
            }
        }
        .foregroundStyle(.primary)
        .fixedSize()
    }

    /// The longest of `AccountLabel.candidates` whose row (text, chevron, red number) is at most `width` points wide,
    /// measured with the font the row uses (Dynamic Type included); the shortest when none is.
    static func fitting(_ label: String, others: Int, in width: CGFloat) -> String {
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        let extra: CGFloat = 4 + 12 + (others > 0 ? 4 + 14 + CGFloat(String(others).count) * 8 : 0)
        let all = AccountLabel.candidates(label)
        return all.first { ($0 as NSString).size(withAttributes: [.font: font]).width + extra <= width } ?? all.last ?? label
    }

    /// The key window's width (an iPhone's mail list is as wide; an iPad's column is measured).
    static var windowWidth: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow }?.bounds.width ?? scenes.first?.screen.bounds.width ?? 390
    }

    static func unreadText(_ n: Int) -> String {
        n == 0 ? String(localized: "No unread mail") : String(localized: "\(n) unread")
    }
}

/// Attach another suite (the same sign-in as the first run: its base domain, or the connect link) or detach one.
/// A detach signs the app out of that account (the tokens revoked at its suite where it answers) and removes its
/// Keychain items, its copy, its outbox and its notifications from this device; nothing on the suite changes.
struct ModifyDomainsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var domain = ""
    @State private var email = ""
    @State private var detaching: String?
    @FocusState private var focus: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.accounts) { ctx in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: ctx.label).font(.body.weight(.semibold))
                                Text(AccountSwitcher.unreadText(ctx.unread)).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer()
                            if ctx.id == model.active?.id {
                                Image(systemName: "checkmark").foregroundStyle(Theme.tint).accessibilityLabel("Active")
                            }
                            Button("Detach", role: .destructive) { detaching = ctx.id }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("detach-\(ctx.label)")
                        }
                        .hearthRow()
                    }
                } header: { Text("Attached") } footer: {
                    Text("Detach signs this app out of that account and removes its copy, its outbox and its notifications from this device. Nothing on the suite changes.")
                }
                Section {
                    TextField("example.com", text: $domain)
                        .textContentType(.URL).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus)
                        .accessibilityLabel("Suite domain")
                        .accessibilityIdentifier("attachDomainField")
                    TextField("you@example.com (optional)", text: $email)
                        .textContentType(.username).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("Your address")
                        .accessibilityIdentifier("attachEmailField")
                    if let error = model.signInError { ErrorLine(message: error) }
                    Button {
                        focus = false
                        Task { await model.signIn(domain: domain, email: email.isEmpty ? nil : email) }
                    } label: {
                        HStack {
                            if model.signingIn { ProgressView() }
                            Text("Sign in and attach").bold()
                        }
                    }
                    .disabled(model.signingIn || domain.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("attachButton")
                } header: { Text("Attach another") } footer: {
                    Text("You sign in on that suite's own page, as on the first run; a connect link from its account page fills this in.")
                }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Hearth Domains")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("modifyDone") }
            }
            .confirmationDialog(detachTitle, isPresented: Binding(get: { detaching != nil }, set: { if !$0 { detaching = nil } }), titleVisibility: .visible) {
                Button("Detach", role: .destructive) {
                    if let id = detaching { Task { await model.detach(id) } }
                    detaching = nil
                }
                .accessibilityIdentifier("confirmDetach")
            }
            .onChange(of: model.connect, initial: true) { _, link in
                guard let link else { return }
                domain = link.baseDomain
                if let e = link.email { email = e }
            }
        }
    }

    private var detachTitle: String {
        let label = detaching.flatMap { model.context($0)?.label } ?? ""
        return String(localized: "Detach \(label)? The app signs out of it and removes its copy, outbox and notifications from this device.")
    }
}
