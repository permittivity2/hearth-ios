import SwiftUI
import HearthAPI
import HearthAuth
import HearthCache

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmSignOut = false
    @State private var notify = false
    @State private var lockOn = true
    @State private var cleared = false

    var body: some View {
        MoreAwareStack {
            List {
                Section {
                    LabeledContent("Address", value: model.account?.email ?? model.active?.email ?? "--")
                    LabeledContent("Suite", value: model.baseDomain ?? "--")
                    if let v = model.index.hearthd { LabeledContent("Suite version", value: "hearthd \(v)") }
                    if let suite = model.api?.suite {
                        Link("Account page", destination: suite.accountBase)
                    }
                    Button("Modify Hearth Domains") { model.signInError = nil; model.showModifyDomains = true }
                        .accessibilityIdentifier("settingsModifyDomains")
                } header: { Text("Account") } footer: {
                    if model.accounts.count > 1 {
                        Text("\(model.accounts.count) accounts attached; the menu by the mail list's title switches between them. Appearance, the lock and the notifications switch are for every account.")
                    }
                }
                .hearthRow()
                Section {
                    if model.index.abilities.isEmpty || model.index.hasBlocks {
                        NavigationLink { BlockedAddressesView() } label: { Label("Blocked addresses", systemImage: "hand.raised") }
                            .accessibilityIdentifier("settingsBlocked")
                    }
                    if model.index.abilities.isEmpty || model.index.hasIdentityRows {
                        NavigationLink { IdentitiesView() } label: { Label("Identities", systemImage: "person.text.rectangle") }
                            .accessibilityIdentifier("settingsIdentities")
                    }
                    if model.index.abilities.isEmpty || model.index.hasAIConsents {
                        NavigationLink { AIApprovalsView() } label: { Label("AI approvals", systemImage: "sparkles") }
                            .accessibilityIdentifier("settingsAI")
                    }
                } header: { Text("Mail and AI") } footer: {
                    Text("Blocked addresses refuse mail; identities are the From lines you write from; AI approvals say what may be sent to the suite's AI.")
                }
                .hearthRow()
                Section {
                    NavigationLink { TabOrderView() } label: { Label("Tab order", systemImage: "rectangle.3.group") }
                        .accessibilityIdentifier("settingsTabOrder")
                    Picker("Appearance", selection: Binding(get: { model.appearance }, set: { model.appearance = $0 })) {
                        ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                    }
                    .accessibilityIdentifier("appearancePicker")
                } header: { Text("Look") } footer: {
                    Text("System follows the light or dark setting of this device.")
                }
                .hearthRow()
                Section {
                    Picker("Sign-in sheet", selection: Binding(get: { model.signInMode }, set: { model.signInMode = $0 })) {
                        Text("Private").tag(SignInMode.private)
                        Text("Shared with Safari").tag(SignInMode.safari)
                    }
                    .accessibilityIdentifier("signInModePicker")
                } header: { Text("Next sign-in") } footer: {
                    SignInModeFooter(mode: model.signInMode)
                }
                .hearthRow()
                Section {
                    Toggle("Lock with \(model.lock.biometryName)", isOn: $lockOn)
                        .onChange(of: lockOn) { _, v in model.lock.enabled = v }
                        .accessibilityIdentifier("lockToggle")
                    if !model.lock.available {
                        Text("This device has no passcode, so the app cannot lock.").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    Toggle("Notify me of new mail", isOn: $notify)
                        .onChange(of: notify) { _, v in
                            model.notifyNewMail = v
                            if v { Task { _ = await Notifier.requestPermission() } }
                        }
                        .accessibilityIdentifier("notifyToggle")
                } header: { Text("On this device") } footer: {
                    Text("For every attached account. iOS checks for new mail in the background when it sees fit -- not on a schedule; opening the app always checks, and while it is open the other accounts are checked every two minutes.")
                }
                .hearthRow()
                Section {
                    LabeledContent("Lists kept", value: "\(model.cache.listCount)")
                    LabeledContent("Waiting in the outbox", value: "\(model.outboxCount)")
                    Button("Clear the copy on this device") {
                        model.cache.clearLists()
                        cleared = true
                    }
                    .accessibilityIdentifier("clearCacheButton")
                    if cleared { Text("Cleared.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                } header: { Text("Offline copy") }
                .hearthRow()
                Section("About") {
                    LabeledContent("Version", value: "\(AppConfig.version) (\(AppConfig.build))")
                    if let src = AppConfig.sourceURL { Link("Source code (Apache-2.0)", destination: src) }
                }
                .hearthRow()
                Section {
                    Button(model.accounts.count > 1 ? "Sign out of this account" : "Sign out", role: .destructive) { confirmSignOut = true }
                        .accessibilityIdentifier("signOutButton")
                }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Settings")
            .titleWithInvites(String(localized: "Settings"), enabled: model.active?.invites != nil)
            .confirmationDialog("Sign out of \(model.active?.label ?? "")? The app is disconnected from it and its copy on this device is removed.", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await model.signOut() } }
            }
            .onAppear {
                notify = model.notifyNewMail
                lockOn = model.lock.enabled
                model.refreshOutboxCount()
            }
        }
    }
}

/// What each sign-in sheet means, in words (Settings and the onboarding).
struct SignInModeFooter: View {
    let mode: SignInMode
    var body: some View {
        switch mode {
        case .private:
            Text("Private: the suite's sign-in page opens on its own, with no question from iOS first. It shares nothing with Safari, so you type your password (and your second factor, if you have one) each time you sign in. The app then stays signed in.")
        case .safari:
            Text("Shared with Safari: iOS first asks whether the app may use the suite's login address (tap Continue). The page shares Safari's cookies, so if you are signed in there, or Safari is a browser your suite trusts, you skip the password or the second factor.")
        }
    }
}
